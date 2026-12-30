import plistlib
from pathlib import Path
from uuid import UUID

from django.conf import settings

from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from catalog.content import targets
from drafts.models import Publication


class Command(BaseCommand):
    help = "Confirm stable catalog keys or change the state of a published schedule."

    def add_arguments(self, parser):
        parser.add_argument("publication", type=UUID)
        parser.add_argument("--stage", type=UUID)
        parser.add_argument("--series", type=UUID)
        parser.add_argument("--circuit", type=UUID)
        parser.add_argument("--season")
        parser.add_argument("--state", choices=["active", "cancelled", "withdrawn"])

    @transaction.atomic
    def handle(self, publication, stage, series, circuit, season, state, **options):
        pub = Publication.objects.select_for_update().filter(pk=publication).first()
        if not pub or not pub.releases.filter(legacy=False).exists():
            raise CommandError("No published v2 schedule")
        if any((stage, series, circuit, season)):
            if not all((stage, series, circuit, season)) or not all(x.int for x in (stage, series, circuit)):
                raise CommandError("All stable keys are required")
            if season != season.strip() or len(season) > 80:
                raise CommandError("Invalid season")
            if not {f"series:{series}", f"circuit:{circuit}"} <= targets().keys():
                raise CommandError("Unknown series or circuit")
            registry = {row["id"]: row for row in plistlib.loads(Path(settings.RA_CONTENT_INDEX).read_bytes())}
            known = registry.get(f"stage:{stage}")
            if known and (known.get("series") != registry[f"series:{series}"]["name"] or
                          known.get("season") != season):
                raise CommandError("Stage contradicts catalog series or season")
            if pub.stage_key and (pub.stage_key, pub.series_key, pub.circuit_key, pub.season) != (
                    stage, series, circuit, season):
                raise CommandError("Existing identity cannot be reassigned")
            if Publication.objects.exclude(pk=pub.pk).filter(stage_key=stage).exists():
                raise CommandError("Stage already assigned")
            pub.stage_key, pub.series_key, pub.circuit_key, pub.season = stage, series, circuit, season
        if state:
            pub.state = state
        pub.save(update_fields=["stage_key", "series_key", "circuit_key", "season", "state"])
