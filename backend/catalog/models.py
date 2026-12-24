import uuid

from django.db import models


class Circuit(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    name = models.CharField(max_length=200)
    is_public = models.BooleanField(default=False)
