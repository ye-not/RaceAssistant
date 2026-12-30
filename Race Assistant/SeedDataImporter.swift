import Foundation
import SwiftData
import UserNotifications

enum SeedDataImporter {

    private static let seedFileName =
        "RaceAssistantSeed"

    private static let seedFileExtension =
        "json"

    private static let importVersionKey =
        "RaceAssistantSeedImportVersion"

    // MARK: - Public

    static func importIfNeeded(
        modelContext: ModelContext,
        defaults: UserDefaults = .standard
    ) {
        guard !modelContext.hasChanges, let seed = loadSeed() else {
            return
        }

        let importedVersion =
            defaults.integer(
                forKey: importVersionKey
            )

        guard importedVersion < seed.schemaVersion else {
            print(
                "Seed уже импортирован. Версия: \(importedVersion)"
            )
            return
        }

        do {
            if importedVersion == 4 && seed.schemaVersion == 5 {
                try append2027(seed, context: modelContext)
            } else {
                try importSeed(seed, modelContext: modelContext)
            }

            let imported = modelContext.insertedModelsArray
            try modelContext.save()
            ScheduleIndex.rememberSeed(imported, defaults: defaults)

            defaults.set(
                seed.schemaVersion,
                forKey: importVersionKey
            )

            print(
                "✅ Seed импортирован. Версия: \(seed.schemaVersion)"
            )

        } catch {
            modelContext.rollback()
            print(
                "❌ Ошибка импорта Seed: \(error)"
            )
        }
    }

    private static let v4Circuits = Set([
        "ADM Raceway",
        "Igora Drive",
        "KazanRing Canyon",
        "Moscow Raceway",
        "Smolensk Ring",
        "Sochi Autodrom",
        "Крепость Грозная",
        "NRing Circuit",
        "Autodromo Internazionale Enzo e Dino Ferrari",
        "Circuit de Spa-Francorchamps",
        "Circuit de la Sarthe",
        "Autódromo José Carlos Pace",
        "Circuit of the Americas",
        "Fuji Speedway",
        "Circuit de Barcelona-Catalunya",
        "Autodromo Nazionale Monza",
        "Albert Park Grand Prix Circuit",
        "Shanghai International Circuit",
        "Suzuka International Racing Course",
        "Miami International Autodrome",
        "Circuit Gilles-Villeneuve",
        "Circuit de Monaco",
        "Red Bull Ring",
        "Silverstone Circuit",
        "Hungaroring",
        "Circuit Zandvoort",
        "Madring",
        "Baku City Circuit",
        "Sepang International Circuit",
        "Marina Bay Street Circuit",
        "Autódromo Hermanos Rodríguez",
        "Las Vegas Strip Circuit",
        "Lusail International Circuit",
        "Yas Marina Circuit",
    ].map(normalized))

    // Build 23 already imported the 2026 seasons. Never replay those files
    // against local edits, deleted events or a newer official snapshot.
    @MainActor
    private static func append2027(_ seed: RaceAssistantSeed, context: ModelContext) throws {
        let conflict = ExternalScheduleError.invalidSchedule("Конфликт данных сезона 2027. Обновление отменено.")
        let circuits = try context.fetch(FetchDescriptor<Circuit>())
        let byName = Dictionary(grouping: circuits) { normalized($0.name) }
        // The v4 circuit inventory is pinned independently of stage usage.
        let additions = seed.referenceData.circuits.filter { !v4Circuits.contains(normalized($0.name)) }
        guard additions.count == 81 else { throw conflict }
        for entry in additions {
            if let local = byName[normalized(entry.name)]?.first {
                guard normalized(local.city) == normalized(entry.city),
                      normalized(local.country) == normalized(entry.country) else { throw conflict }
            }
        }
        try importCircuits(additions.filter { byName[normalized($0.name)] == nil }, modelContext: context)
        let existing = try context.fetch(FetchDescriptor<Championship>())
        for series in seed.series {
            let incoming = series.seasons.filter { $0.declaredEndYear == 2027 }
            guard !incoming.isEmpty else { continue }
            let matches = existing.filter { normalized($0.name) == normalized(series.name) }
            guard matches.count <= 1 else { throw conflict }
            let legacy = series.seasons.contains { $0.declaredEndYear == 2026 }
            if legacy && matches.isEmpty { continue } // deleted series
            let championship: Championship
            if let stored = matches.first {
                guard legacy else { throw conflict }
                championship = stored
            } else {
                championship = Championship(name: series.name, organizer: series.organizer)
                context.insert(championship)
            }
            for item in incoming {
                guard !championship.seasons.contains(where: {
                    normalized($0.displayName) == normalized(item.resolvedName) || $0.year == item.resolvedLegacyYear
                }) else { throw conflict }
                let season = try findOrCreateSeason(item: item, championship: championship, modelContext: context)
                for entry in item.stages {
                    let key = normalized(entry.circuitName)
                    guard key.isEmpty || (byName[key]?.count ?? 0) <= 1 else { throw conflict }
                    try insertStage(item: entry, season: season, modelContext: context)
                }
            }
        }
        for schedule in seed.scheduleImports where ["2027", "2026/27"].contains(schedule.seasonName ?? "") {
            try importSchedule(schedule, modelContext: context)
        }
    }

    @MainActor
    static func fillEmptyBundledSchedules(modelContext: ModelContext) {
        guard let seed = loadSeed() else { return }
        do {
            let existingClasses = try modelContext.fetch(FetchDescriptor<RaceClass>())
            try importRaceClasses(seed.referenceData.raceClasses.filter { item in
                !existingClasses.contains { normalized($0.shortName) == normalized(item.shortName) }
            }, modelContext: modelContext)
            let liveChampionships = try modelContext.fetch(FetchDescriptor<Championship>())
            for schedule in seed.scheduleImports {
                guard liveChampionships.contains(where: { normalized($0.name) == normalized(schedule.seriesName) }) else { continue }

                if try findStage(seriesName: schedule.seriesName, seasonName: schedule.seasonName,
                    seasonYear: schedule.seasonYear, stageName: schedule.stageName, modelContext: modelContext) == nil,
                   let series = seed.series.first(where: { normalized($0.name) == normalized(schedule.seriesName) }),
                   let seasonItem = series.seasons.first(where: {
                       (schedule.seasonName == nil || $0.resolvedName == schedule.seasonName)
                       && (schedule.seasonYear == nil || $0.resolvedLegacyYear == schedule.seasonYear)
                       && $0.stages.contains { normalized($0.name) == normalized(schedule.stageName) }
                   }),
                   let stageItem = seasonItem.stages.first(where: { normalized($0.name) == normalized(schedule.stageName) }) {
                    let championship = try findOrCreateChampionship(name: series.name, organizer: series.organizer, modelContext: modelContext)
                    let season = try findOrCreateSeason(item: seasonItem, championship: championship, modelContext: modelContext)
                    if try findCircuit(name: stageItem.circuitName, modelContext: modelContext) == nil,
                       let circuit = seed.referenceData.circuits.first(where: { normalized($0.name) == normalized(stageItem.circuitName) }) {
                        try importCircuits([circuit], modelContext: modelContext)
                    }
                    try findOrCreateStage(item: stageItem, season: season, modelContext: modelContext)
                }
                guard let stage = try findStage(seriesName: schedule.seriesName,
                    seasonName: schedule.seasonName, seasonYear: schedule.seasonYear,
                    stageName: schedule.stageName, modelContext: modelContext),
                    stage.scheduleEvents.isEmpty else { continue }
                try importSchedule(schedule, modelContext: modelContext)
            }
            try modelContext.save()
        } catch { modelContext.rollback(); print("Заполнение пустых расписаний: \(error)") }
    }

    /// Restore missing circuit links from the catalog, without recreating deleted series.
    @MainActor
    static func repairBundledStageLinks(modelContext: ModelContext) {
        guard let seed = loadSeed() else { return }
        do {
            let championships = try modelContext.fetch(FetchDescriptor<Championship>())
            for series in seed.series {
                let matches = championships.filter { normalized($0.name) == normalized(series.name) }
                guard matches.count == 1, let championship = matches.first else { continue }
                for sourceSeason in series.seasons {
                    let seasons = championship.seasons.filter { $0.displayName == sourceSeason.resolvedName }
                    guard seasons.count == 1, let season = seasons.first else { continue }
                    let groups = Dictionary(grouping: sourceSeason.stages) { normalized($0.name) }
                    for item in sourceSeason.stages {
                        let key = normalized(item.name)
                        var candidates = season.stages.filter { normalized($0.name) == key }
                        if let group = groups[key], group.count > 1 {
                            let start = try parseDate(item.startDate)
                            let end = try parseDate(item.endDate)
                            candidates = candidates.filter { $0.startDate == start && $0.endDate == end }
                        }
                        guard candidates.count == 1, let stage = candidates.first, stage.circuit == nil else { continue }
                        if try findCircuit(name: item.circuitName, modelContext: modelContext) == nil,
                           let reference = seed.referenceData.circuits.first(where: { normalized($0.name) == normalized(item.circuitName) }) {
                            try importCircuits([reference], modelContext: modelContext)
                        }
                        stage.circuit = try findCircuit(name: item.circuitName, modelContext: modelContext)
                    }
                }
            }
            try modelContext.save()
        } catch { modelContext.rollback(); print("Привязки автодромов: \(error)") }
    }

    // MARK: - Load JSON

    private static func loadSeed()
        -> RaceAssistantSeed? {

        guard let url =
            Bundle.main.url(
                forResource: seedFileName,
                withExtension:
                    seedFileExtension
            )
        else {
            print(
                "❌ RaceAssistantSeed.json не найден в Bundle"
            )

            return nil
        }

        do {
            let data =
                try Data(
                    contentsOf: url
                )

            let decoder =
                JSONDecoder()

            var seed = try decoder.decode(RaceAssistantSeed.self, from: data)
            for name in seed.scheduleFiles ?? [] {
                guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
                    throw ExternalScheduleError.invalidSchedule("Не найден файл \(name).json")
                }
                let file = try decoder.decode(ExternalScheduleFile.self, from: Data(contentsOf: url))
                seed.scheduleImports.append(contentsOf: file.scheduleImports.map { $0.asSeedScheduleImport })
            }
            return seed

        } catch {
            print(
                "❌ Ошибка чтения RaceAssistantSeed.json: \(error)"
            )

            return nil
        }
    }

    /// Import the supplied test series into a new transient store only.
    @MainActor static func testCalendar(_ bytes: Data, in container: ModelContainer) throws {
        guard container.configurations.allSatisfy({ $0.isStoredInMemoryOnly }) else {
            throw OfficialSchedule.Failure.conflict
        }
        var seed = try JSONDecoder().decode(RaceAssistantSeed.self, from: bytes)
        // The middle round uses relative times and the standard v2 publication path.
        seed.scheduleImports.removeAll { $0.stageName == "RATS · Гоночный день" }
        try importSeed(seed, modelContext: container.mainContext)
        try container.mainContext.save()
    }

    // MARK: - Main Import

    private static func importSeed(
        _ seed: RaceAssistantSeed,
        modelContext: ModelContext
    ) throws {

        try importRoles(
            seed.referenceData.roles,
            modelContext: modelContext
        )

        try importRaceClasses(
            seed.referenceData.raceClasses,
            modelContext: modelContext
        )

        try importCircuits(
            seed.referenceData.circuits,
            modelContext: modelContext
        )

        try normalizeLegacyCircuits(
            modelContext: modelContext
        )

        try importSeries(
            seed.series,
            modelContext: modelContext
        )

        for scheduleImport in seed.scheduleImports {
            try importSchedule(
                scheduleImport,
                modelContext: modelContext
            )
        }
    }

    // MARK: - Roles

    private static func importRoles(
        _ items: [SeedRole],
        modelContext: ModelContext
    ) throws {

        let existing =
            try modelContext.fetch(
                FetchDescriptor<Role>()
            )

        for item in items {

            let alreadyExists =
                existing.contains { role in

                    normalized(
                        role.shortName
                    )
                    ==
                    normalized(
                        item.shortName
                    )

                    ||
                    
                    normalized(
                        role.name
                    )
                    ==
                    normalized(
                        item.name
                    )
                }

            guard !alreadyExists else {
                continue
            }

            let role =
                Role(
                    name:
                        item.name,
                    shortName:
                        item.shortName,
                    active:
                        item.active
                )

            modelContext.insert(
                role
            )
        }
    }

    // MARK: - Classes

    private static func importRaceClasses(
        _ items: [SeedRaceClass],
        modelContext: ModelContext
    ) throws {

        let existing =
            try modelContext.fetch(
                FetchDescriptor<RaceClass>()
            )

        for item in items {

            let alreadyExists =
                existing.contains { raceClass in

                    normalized(
                        raceClass.shortName
                    )
                    ==
                    normalized(
                        item.shortName
                    )

                    ||

                    normalized(
                        raceClass.name
                    )
                    ==
                    normalized(
                        item.name
                    )
                }

            guard !alreadyExists else {
                continue
            }

            let raceClass =
                RaceClass(
                    name:
                        item.name,
                    shortName:
                        item.shortName,
                    active:
                        item.active
                )

            modelContext.insert(
                raceClass
            )
        }
    }

    // MARK: - Circuits

    private static func importCircuits(
        _ items: [SeedCircuit],
        modelContext: ModelContext
    ) throws {

        let existing =
            try modelContext.fetch(
                FetchDescriptor<Circuit>()
            )

        for item in items {

            if let existingCircuit =
                existing.first(
                    where: {
                        normalized(
                            $0.name
                        )
                        ==
                        normalized(
                            item.name
                        )
                    }
                ) {

                if existingCircuit.shortName.isEmpty { existingCircuit.shortName = item.shortName }
                if existingCircuit.city.isEmpty { existingCircuit.city = item.city }
                if existingCircuit.country.isEmpty { existingCircuit.country = item.country }
                if existingCircuit.lengthMeters == nil, let meters = item.lengthMeters, meters > 0 {
                    existingCircuit.lengthMeters = Double(meters)
                }
                continue
            }

            let circuit =
                Circuit(
                    name:
                        item.name,
                    shortName:
                        item.shortName,
                    city:
                        item.city,
                    country:
                        item.country
                )

            if let meters = item.lengthMeters, meters > 0 { circuit.lengthMeters = Double(meters) }
            modelContext.insert(circuit)
        }
    }

    // MARK: - Legacy circuit normalization

    private static func normalizeLegacyCircuits(
        modelContext: ModelContext
    ) throws {

        struct Rule {
            let canonicalName: String
            let city: String
            let country: String
            let aliases: [String]
        }

        let rules = [
            Rule(
                canonicalName: "KazanRing Canyon",
                city: "Казань",
                country: "Россия",
                aliases: [
                    "KazanRing"
                ]
            ),
            Rule(
                canonicalName: "NRing Circuit",
                city: "Нижний Новгород",
                country: "Россия",
                aliases: [
                    "NRing",
                    "Nring Curcuit",
                    "Nring Circuit"
                ]
            )
        ]

        var circuits = try modelContext.fetch(
            FetchDescriptor<Circuit>()
        )

        let stages = try modelContext.fetch(
            FetchDescriptor<Stage>()
        )

        for rule in rules {

            let acceptedNames = Set(
                ([rule.canonicalName] + rule.aliases)
                    .map { normalized($0) }
            )

            var matches = circuits.filter { circuit in
                acceptedNames.contains(
                    normalized(circuit.name)
                )
            }

            guard !matches.isEmpty else {
                continue
            }

            let canonical =
                matches.first(
                    where: {
                        normalized($0.name) ==
                        normalized(rule.canonicalName)
                    }
                )
                ?? matches[0]

            canonical.name = rule.canonicalName
            canonical.city = rule.city
            canonical.country = rule.country

            matches.removeAll { circuit in
                circuit === canonical
            }

            for duplicate in matches {
                canonical.followsCircuit = canonical.followsCircuit || duplicate.followsCircuit
                for stage in stages {
                    if let stageCircuit = stage.circuit,
                       stageCircuit === duplicate {
                        stage.circuit = canonical
                    }
                }

                modelContext.delete(duplicate)
            }

            circuits = try modelContext.fetch(
                FetchDescriptor<Circuit>()
            )
        }
    }

    // MARK: - Championships / Seasons / Stages

    private static func importSeries(
        _ series: [SeedSeries],
        modelContext: ModelContext
    ) throws {

        for seriesItem in series {

            let championship =
                try findOrCreateChampionship(
                    name:
                        seriesItem.name,
                    organizer:
                        seriesItem.organizer,
                    modelContext:
                        modelContext
                )

            for seasonItem in
                seriesItem.seasons {

                let previousSeasons = championship.seasons
                let season =
                    try findOrCreateSeason(
                        item: seasonItem,
                        championship: championship,
                        modelContext: modelContext
                    )

                // Distinguish repeated names in the input without backfilling an
                // existing group whose dates or membership a user may have edited.
                let groups = Dictionary(grouping: seasonItem.stages) { normalized($0.name) }
                let insertingSeason = !previousSeasons.contains { $0 === season }
                for stageItem in seasonItem.stages {
                    let key = normalized(stageItem.name)
                    if let group = groups[key], group.count > 1 {
                        guard insertingSeason else { continue }
                        try insertStage(item: stageItem, season: season, modelContext: modelContext)
                        continue
                    }
                    try findOrCreateStage(
                        item:
                            stageItem,
                        season:
                            season,
                        modelContext:
                            modelContext
                    )
                }
            }
        }
    }

    // MARK: Championship

    private static func findOrCreateChampionship(
        name: String,
        organizer: String,
        modelContext: ModelContext
    ) throws -> Championship {

        let championships =
            try modelContext.fetch(
                FetchDescriptor<Championship>()
            )

        let matches = championships.filter { normalized($0.name) == normalized(name) }
        guard matches.count <= 1 else {
            throw ExternalScheduleError.invalidSchedule("Неоднозначная серия. Импорт отменён.")
        }
        if let existing = matches.first {
            // Не перетираем пользовательское значение,
            // если организатор уже заполнен.
            if existing.organizer
                .trimmingCharacters(
                    in:
                        .whitespacesAndNewlines
                )
                .isEmpty {

                existing.organizer =
                    organizer
            }

            return existing
        }

        let championship =
            Championship(
                name: name,
                organizer:
                    organizer
            )

        modelContext.insert(
            championship
        )

        return championship
    }

    // MARK: Season

    private static func findOrCreateSeason(
        item: SeedSeason,
        championship: Championship,
        modelContext: ModelContext
    ) throws -> Season {

        let seasonName = item.resolvedName
        let legacyYear = item.resolvedLegacyYear

        if let existing = championship.seasons.first(
            where: { season in
                normalized(season.displayName) == normalized(seasonName)
                || (legacyYear != nil && season.year == legacyYear)
            }
        ) {
            // Migrate old stored seasons forward without overwriting user-entered data.
            if existing.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                existing.name = seasonName
            }

            if existing.declaredStartYear == nil {
                existing.declaredStartYear = item.declaredStartYear ?? legacyYear
            }

            if existing.declaredEndYear == nil {
                existing.declaredEndYear = item.declaredEndYear ?? item.declaredStartYear ?? legacyYear
            }

            return existing
        }

        let season = Season(
            name: seasonName,
            declaredStartYear: item.declaredStartYear ?? legacyYear,
            declaredEndYear: item.declaredEndYear ?? item.declaredStartYear ?? legacyYear,
            championship: championship
        )

        modelContext.insert(season)
        championship.seasons.append(season)

        return season
    }

    // MARK: Stage

    @discardableResult
    private static func findOrCreateStage(
        item: SeedStage,
        season: Season,
        modelContext: ModelContext
    ) throws -> Stage {

        if let existing =
            season.stages.first(
                where: {
                    normalized(
                        $0.name
                    )
                    ==
                    normalized(
                        item.name
                    )
                }
            ) {

            // Намеренно НЕ переписываем даты,
            // если этап уже существует и пользователь
            // редактировал его вручную.

            if existing.circuit == nil {
                existing.circuit =
                    try findCircuit(
                        name:
                            item.circuitName,
                        modelContext:
                            modelContext
                    )
            }

            return existing
        }

        return try insertStage(item: item, season: season, modelContext: modelContext)
    }

    @discardableResult
    private static func insertStage(
        item: SeedStage, season: Season, modelContext: ModelContext
    ) throws -> Stage {
        let startDate = try parseDate(item.startDate)

        let endDate =
            try parseDate(
                item.endDate
            )

        let circuit =
            try findCircuit(
                name:
                    item.circuitName,
                modelContext:
                    modelContext
            )

        let stage =
            Stage(
                name:
                    item.name,
                startDate:
                    startDate,
                endDate:
                    endDate,
                season:
                    season,
                circuit:
                    circuit
            )

        stage.eventKindRaw = item.eventKind?.rawValue
        modelContext.insert(
            stage
        )

        season.stages.append(
            stage
        )

        return stage
    }

    // MARK: - Schedule

    private static func importSchedule(
        _ schedule: SeedScheduleImport,
        modelContext: ModelContext
    ) throws {

        guard let stage =
            try findStage(
                seriesName:
                    schedule.seriesName,
                seasonName:
                    schedule.seasonName,
                seasonYear:
                    schedule.seasonYear,
                stageName:
                    schedule.stageName,
                modelContext:
                    modelContext
            )
        else {
            print(
                "❌ Этап для расписания не найден: \(schedule.seriesName) / \(schedule.stageName)"
            )

            return
        }

        guard stage.officialSnapshot == nil else { return }
        stage.scheduleTimeZoneIdentifier = schedule.timeZoneIdentifier
        let allRoles =
            try modelContext.fetch(
                FetchDescriptor<Role>()
            )

        let allClasses =
            try modelContext.fetch(
                FetchDescriptor<RaceClass>()
            )

        var importedCount = 0
        var skippedCount = 0

        for item in schedule.events {

            guard let startTime =
                item.startTime
            else {
                // В исходном XLS есть несколько строк
                // без времени начала.
                // Для MVP их безопаснее пропустить,
                // чем выдумывать время.

                print(
                    "⚠️ Пропущена строка XLS \(item.sourceRow): нет времени начала — \(item.title)"
                )

                skippedCount += 1

                continue
            }

            let plannedStart =
                try combine(
                    dateString:
                        item.date,
                    timeString:
                        startTime,
                    timeZoneIdentifier: schedule.timeZoneIdentifier
                )
            let plannedDuration: Int

            if let endTime = item.endTime {

                let plannedEnd =
                    try combine(
                        dateString: item.date,
                        timeString: endTime,
                        timeZoneIdentifier: schedule.timeZoneIdentifier
                    )

                let calculatedDuration: Int
                if plannedEnd < plannedStart || (plannedEnd == plannedStart && item.durationMinutes > 0) {
                    // The legacy format carries only a clock time for the end.
                    // Accept rollover only when the elapsed minutes confirm it.
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = schedule.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
                    let end = plannedStart.addingTimeInterval(Double(item.durationMinutes) * 60)
                    let clock: Set<Calendar.Component> = [.hour, .minute, .second]
                    guard item.durationMinutes > 0,
                          calendar.dateComponents(clock, from: end) == calendar.dateComponents(clock, from: plannedEnd) else {
                        throw ExternalScheduleError.invalidSchedule("Неоднозначное время окончания: \(item.title)")
                    }
                    calculatedDuration = item.durationMinutes
                } else {
                    calculatedDuration = Int(plannedEnd.timeIntervalSince(plannedStart) / 60)
                }

                plannedDuration = calculatedDuration

                if calculatedDuration != item.durationMinutes {
                    print(
                        """
                        ⚠️ Schedule duration mismatch
                        Source row: \(item.sourceRow)
                        Event: \(item.title)
                        Date: \(item.date)
                        Time: \(startTime)–\(endTime)
                        XLS duration: \(item.durationMinutes) min
                        Calculated duration: \(calculatedDuration) min
                        Using calculated duration.
                        """
                    )
                }

            } else {

                plannedDuration = item.durationMinutes
            }
            // Защита от повторного импорта:
            // одна и та же строка определяется
            // названием + точным временем начала.

            let alreadyExists =
                stage.scheduleEvents
                    .contains { event in

                        normalized(
                            event.title
                        )
                        ==
                        normalized(
                            item.title
                        )

                        &&

                        abs(
                            event.plannedStart
                                .timeIntervalSince(
                                    plannedStart
                                )
                        ) < 1
                    }

            if alreadyExists {
                skippedCount += 1
                continue
            }

            let event =
                ScheduleEvent(
                    title:
                        item.title,
                    plannedStart:
                        plannedStart,
                    plannedDuration:
                        plannedDuration,
                    stage:
                        stage,
                    isRace:
                        item.isRace,
                    groupID:
                        item.groupID,
                    remind10Minutes:
                        item.remind10Minutes,
                    remind5Minutes:
                        item.remind5Minutes,
                    remind1Minute:
                        item.remind1Minute
                )

            modelContext.insert(
                event
            )

            stage.scheduleEvents.append(
                event
            )

            // MARK: Classes

            for shortName in
                item.classShortNames {

                guard let raceClass =
                    allClasses.first(
                        where: {
                            normalized(
                                $0.shortName
                            )
                            ==
                            normalized(
                                shortName
                            )
                        }
                    )
                else {
                    print(
                        "⚠️ Класс не найден: \(shortName), строка \(item.sourceRow)"
                    )

                    continue
                }

                let eventClass =
                    EventClass(
                        scheduleEvent:
                            event,
                        raceClass:
                            raceClass
                    )

                modelContext.insert(
                    eventClass
                )

                event.eventClasses.append(
                    eventClass
                )
            }

            // MARK: Roles

            for shortName in
                item.roleShortNames {

                guard let role =
                    allRoles.first(
                        where: {
                            normalized(
                                $0.shortName
                            )
                            ==
                            normalized(
                                shortName
                            )
                        }
                    )
                else {
                    print(
                        "⚠️ Роль не найдена: \(shortName), строка \(item.sourceRow)"
                    )

                    continue
                }

                let eventRole =
                    EventRole(
                        scheduleEvent:
                            event,
                        role:
                            role
                    )

                modelContext.insert(
                    eventRole
                )

                event.eventRoles.append(
                    eventRole
                )
            }

            importedCount += 1
        }

        // An imported schedule makes its actual classes available in the stage editor.
        for value in stage.scheduleEvents.flatMap({ $0.eventClasses.compactMap(\.raceClass) }) {
            if !stage.isTesting && !stage.raceClasses.contains(where: { $0 === value }) { stage.raceClasses.append(value) }
            if let series = stage.season?.championship,
               !series.raceClasses.contains(where: { $0 === value }) { series.raceClasses.append(value) }
        }
        if !stage.isTesting { stage.classesConfigured = true }
        print(
            "✅ Расписание импортировано: \(importedCount), пропущено: \(skippedCount)"
        )
    }

    // MARK: - Find Stage

    private static func findStage(
        seriesName: String,
        seasonName: String?,
        seasonYear: Int?,
        stageName: String,
        modelContext: ModelContext
    ) throws -> Stage? {

        let championships =
            try modelContext.fetch(
                FetchDescriptor<Championship>()
            )

        let seriesMatches = championships.filter { normalized($0.name) == normalized(seriesName) }
        guard seriesMatches.count <= 1 else {
            throw ExternalScheduleError.invalidSchedule("Неоднозначная серия. Импорт отменён.")
        }
        guard let championship = seriesMatches.first else { return nil }

        let seasons = championship.seasons.filter { candidate in
            if let seasonName,
               normalized(candidate.displayName) == normalized(seasonName) {
                return true
            }

            if let seasonYear, candidate.year == seasonYear {
                return true
            }

            return false
        }

        guard seasons.count <= 1 else {
            throw ExternalScheduleError.invalidSchedule("Неоднозначный сезон для «\(stageName)». Импорт отменён.")
        }
        guard let season = seasons.first else { return nil }

        let matches = season.stages.filter { normalized($0.name) == normalized(stageName) }
        guard matches.count <= 1 else {
            throw ExternalScheduleError.invalidSchedule("Несколько этапов с названием «\(stageName)». Импорт отменён.")
        }
        return matches.first
    }

    // MARK: - Find Circuit

    private static func findCircuit(
        name: String,
        modelContext: ModelContext
    ) throws -> Circuit? {
        guard !normalized(name).isEmpty else { return nil }
        let circuits =
            try modelContext.fetch(
                FetchDescriptor<Circuit>()
            )

        return circuits.first(
            where: {
                normalized(
                    $0.name
                )
                ==
                normalized(
                    name
                )
            }
        )
    }

    // MARK: - Date Helpers

    private static func parseDate(
        _ value: String
    ) throws -> Date {

        let formatter =
            DateFormatter()

        formatter.calendar =
            Calendar(
                identifier:
                    .gregorian
            )

        formatter.locale =
            Locale(
                identifier:
                    "en_US_POSIX"
            )

        formatter.timeZone =
            TimeZone.current

        formatter.dateFormat =
            "yyyy-MM-dd"

        guard let date =
            formatter.date(
                from: value
            )
        else {
            throw SeedImportError.invalidDate(
                value
            )
        }

        return date
    }

    private static func combine(
        dateString: String,
        timeString: String,
        timeZoneIdentifier: String? = nil
    ) throws -> Date {

        let formatter =
            DateFormatter()

        formatter.calendar =
            Calendar(
                identifier:
                    .gregorian
            )

        formatter.locale =
            Locale(
                identifier:
                    "en_US_POSIX"
            )

        if let identifier = timeZoneIdentifier {
            guard let zone = TimeZone(identifier: identifier) else {
                throw ExternalScheduleError.invalidSchedule("Неизвестный часовой пояс: \(identifier)")
            }
            formatter.timeZone = zone
        } else {
            formatter.timeZone = TimeZone.current
        }

        if timeString.count > 5 {
            formatter.dateFormat =
                "yyyy-MM-dd HH:mm:ss"
        } else {
            formatter.dateFormat =
                "yyyy-MM-dd HH:mm"
        }

        let value =
            "\(dateString) \(timeString)"

        guard let date =
            formatter.date(
                from: value
            )
        else {
            throw SeedImportError.invalidDate(
                value
            )
        }

        return date
    }

    // MARK: - Normalization

    nonisolated private static func normalized(
        _ value: String
    ) -> String {

        value
            .trimmingCharacters(
                in:
                    .whitespacesAndNewlines
            )
            .lowercased()
    }
}


// MARK: - JSON Models

private struct RaceAssistantSeed: Decodable {
    let schemaVersion: Int
    let generatedFrom: String
    

    let referenceData: SeedReferenceData

    let series: [SeedSeries]

    var scheduleImports: [SeedScheduleImport]
    let scheduleFiles: [String]?
}


private struct SeedReferenceData:
    Decodable {

    let roles:
        [SeedRole]

    let raceClasses:
        [SeedRaceClass]

    let circuits:
        [SeedCircuit]
}


private struct SeedRole:
    Decodable {

    let name: String
    let shortName: String
    let active: Bool
}


private struct SeedRaceClass:
    Decodable {

    let name: String
    let shortName: String
    let active: Bool
}


private struct SeedCircuit:
    Decodable {

    let name: String
    let shortName: String
    let city: String
    let country: String
    let lengthMeters: Int?
}


private struct SeedSeries:
    Decodable {

    let name: String
    let organizer: String
    let discipline: String

    let seasons:
        [SeedSeason]
}


private struct SeedSeason: Decodable {
    let name: String?
    let declaredStartYear: Int?
    let declaredEndYear: Int?
    let year: Int?
    let stages: [SeedStage]

    var resolvedName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }

        if let year {
            return String(year)
        }

        return "Сезон"
    }

    var resolvedLegacyYear: Int? {
        year ?? declaredStartYear
    }
}


private struct SeedStage:
    Decodable {
    let eventKind: MotorsportKind?

    let name: String
    let format: String
    let circuitName: String
    let startDate: String
    let endDate: String

    // Резервируем поле в формате seed уже сейчас.
    // В SwiftData начнём сохранять его после добавления
    // streamURL в модель Stage и UI.
    let streamURL: String?
}


private struct SeedScheduleImport: Decodable {
    let seriesName: String
    let seasonName: String?
    let seasonYear: Int?
    let stageName: String
    let timeZoneIdentifier: String?
    let events: [SeedScheduleEvent]
}


struct SeedScheduleEvent:
    Decodable {

    let sourceRow: Int

    let date: String

    let startTime: String?
    let endTime: String?

    let durationMinutes: Int

    let title: String
    let type: String
    let isRace: Bool
    let groupID: String?

    let classShortNames:
        [String]

    let roleShortNames:
        [String]

    let sourceParticipantsText:
        String?

    let sourceOfficialsText:
        String?

    let remind10Minutes: Bool
    let remind5Minutes: Bool
    let remind1Minute: Bool
}


// MARK: - Errors

private enum SeedImportError:
    LocalizedError {

    case invalidDate(String)

    var errorDescription:
        String? {

        switch self {

        case .invalidDate(
            let value
        ):
            return
                "Некорректная дата: \(value)"
        }
    }
}

// MARK: - External JSON exchange

extension SeedDataImporter {

    struct ExternalImportResult {
        let stageCount: Int
        let eventCount: Int
    }

    /// Imports an operational JSON selected by the user.
    /// Only schedules explicitly present in `scheduleImports` are replaced.
    /// Stage settings (role, notification mode, reminder offsets) are preserved.
    @MainActor
    static func importExternalJSON(
        from url: URL,
        modelContext: ModelContext,
        expectedStage: Stage? = nil,
        updateReminders: Bool = true
    ) throws -> ExternalImportResult {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let file = try JSONDecoder().decode(ExternalScheduleFile.self, from: data)
        if file.scheduleImports.isEmpty {
            throw ExternalScheduleError.invalidSchedule("Файл не содержит расписания")
        }
        var plans: [(schedule: ExternalScheduleImport, stage: Stage, protected: [(ScheduleEvent, Int)])] = []
        var seenStages = Set<PersistentIdentifier>()
        let storedSC = try modelContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        let interruptedRaceIDs = Set(try modelContext.fetch(FetchDescriptor<RaceInterruption>()).map(\.raceID))
        // Validate the full batch BEFORE deleting any event or notification.
        for schedule in file.scheduleImports {
            guard let stage = try findStage(seriesName: schedule.seriesName,
                seasonName: schedule.seasonName, seasonYear: schedule.seasonYear,
                stageName: schedule.stageName, modelContext: modelContext) else {
                throw ExternalScheduleError.stageNotFound(schedule.stageName)
            }
            if let kind = schedule.eventKind, stage.eventKind != kind {
                throw ExternalScheduleError.invalidSchedule("Тип мероприятия не совпадает.")
            }
            guard stage.officialSnapshot == nil else { throw ExternalScheduleError.invalidSchedule("Используйте обновление по идентификаторам сессий.") }
            if let expectedStage, stage !== expectedStage {
                throw ExternalScheduleError.invalidSchedule("Выбран файл другого этапа: \(schedule.stageName)")
            }
            guard !stage.scheduleEvents.contains(where: { interruptedRaceIDs.contains($0.notificationID) }) else {
                throw ExternalScheduleError.invalidSchedule(
                    "На этапе есть локальная история красного флага. Импорт отменён, чтобы сохранить первоначальную гонку, продолжение и записи SC.")
            }
            guard seenStages.insert(stage.persistentModelID).inserted else {
                throw ExternalScheduleError.invalidSchedule("Этап повторяется в файле: \(stage.name)")
            }
            var starts: [Date] = []
            var keys = Set<String>()
            for item in schedule.events {
                guard let time = item.startTime, item.durationMinutes >= 0 else {
                    throw ExternalScheduleError.invalidSchedule("Нет времени или неверная длительность: \(item.title)")
                }
                let start = try combine(dateString: item.date, timeString: time, timeZoneIdentifier: schedule.timeZoneIdentifier)
                starts.append(start)
                if let end = item.endTime { _ = try combine(dateString: item.date, timeString: end, timeZoneIdentifier: schedule.timeZoneIdentifier) }
                let key = "\(normalized(item.title))|\(start.timeIntervalSince1970)"
                guard keys.insert(key).inserted else {
                    throw ExternalScheduleError.invalidSchedule("Повтор события: \(item.title) · \(time)")
                }
            }
            var protected: [(ScheduleEvent, Int)] = []
            var usedIndexes = Set<Int>()
            for old in stage.scheduleEvents {
                let hasFact = old.actualStart != nil || old.actualDuration != nil || old.status != "scheduled"
                let hasRaceData = old.circuitConfiguration != nil || storedSC.contains { $0.scheduleEvent === old }
                guard hasFact || hasRaceData else { continue }
                let candidates = schedule.events.indices.filter { index in
                    let item = schedule.events[index]
                    guard item.isRace == old.isRace,
                          Calendar.current.isDate(starts[index], inSameDayAs: old.plannedStart) else { return false }
                    return normalized(item.title) == normalized(old.title) &&
                        Set(item.classShortNames) == Set(old.eventClasses.compactMap { $0.raceClass?.shortName })
                }
                let exact = candidates.filter { abs(starts[$0].timeIntervalSince(old.plannedStart)) < 1 }
                // Without a stable external ID a shifted row cannot safely inherit
                // any recorded result, even if a configuration or SC period exists.
                let matches = exact.isEmpty && hasRaceData && !hasFact ? candidates : exact
                guard matches.count == 1, let index = matches.first, usedIndexes.insert(index).inserted else {
                    throw ExternalScheduleError.invalidSchedule(
                        "Сессия с локальными данными (факт / SC / конфигурация) не найдена однозначно в новом расписании: \(old.title). Импорт отменён, записи сохранены.")
                }
                protected.append((old, index))
            }
            plans.append((schedule, stage, protected))
        }
        try modelContext.save()
        var oldNotificationIDs: [UUID] = []
        do {
            if let refs = file.referenceData {
                try importRoles(refs.roles ?? [], modelContext: modelContext)
                try importRaceClasses(refs.raceClasses ?? [], modelContext: modelContext)
                try importCircuits(refs.circuits ?? [], modelContext: modelContext)
            }
            for plan in plans {
                let stage = plan.stage
                stage.scheduleTimeZoneIdentifier = plan.schedule.timeZoneIdentifier
                var preserved: [(Int, [SafetyCarPeriod], UUID, Date?, Int?, String, CircuitConfiguration?)] = []
                for (event, index) in plan.protected {
                    let periods = storedSC.filter { $0.scheduleEvent === event }
                    preserved.append((index, periods, event.notificationID, event.actualStart, event.actualDuration, event.status, event.circuitConfiguration))
                    event.safetyCarPeriods.removeAll()
                    for period in periods { period.scheduleEvent = nil }
                }
                let oldEvents = stage.scheduleEvents
                oldNotificationIDs.append(contentsOf: oldEvents.map { $0.notificationID })
                stage.scheduleEvents.removeAll()
                for event in oldEvents { modelContext.delete(event) }
                try importSchedule(plan.schedule.asSeedScheduleImport, modelContext: modelContext)
                for (index, periods, id, actualStart, actualDuration, status, configuration) in preserved {
                    let item = plan.schedule.events[index]
                    let start = try combine(dateString: item.date, timeString: item.startTime!, timeZoneIdentifier: plan.schedule.timeZoneIdentifier)
                    guard let replacement = stage.scheduleEvents.first(where: {
                        normalized($0.title) == normalized(item.title) && abs($0.plannedStart.timeIntervalSince(start)) < 1
                    }) else { throw ExternalScheduleError.invalidSchedule("Не удалось восстановить связь SC") }
                    replacement.notificationID = id
                    replacement.actualStart = actualStart
                    replacement.actualDuration = actualDuration
                    replacement.status = status
                    replacement.circuitConfiguration = configuration
                    for period in periods { period.scheduleEvent = replacement }
                }
                stage.scheduleUpdatedAt = Date()
            }
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        // Mutate notifications only after the database transaction succeeds.
        if updateReminders {
            let ids = oldNotificationIDs.flatMap { id in [10, 5, 1, 0].map { "raceassistant-\(id.uuidString)-\($0)" } }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
            Task { @MainActor in
                for plan in plans { await NotificationManager.shared.rescheduleNotifications(for: plan.stage) }
                PhoneWatchConnectivityManager.shared.sendPreferredStage()
            }
        }
        return ExternalImportResult(stageCount: plans.count,
                                    eventCount: plans.reduce(0) { $0 + $1.stage.scheduleEvents.count })
    }

    /// Exports the current stored schedules, not the bundled seed.
    static func exportCurrentJSON(modelContext: ModelContext, stage selectedStage: Stage? = nil) throws -> Data {
        let championships = try modelContext.fetch(FetchDescriptor<Championship>())
        let roles = try modelContext.fetch(FetchDescriptor<Role>())
        let classes = try modelContext.fetch(FetchDescriptor<RaceClass>())
        let circuits = try modelContext.fetch(FetchDescriptor<Circuit>())

        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone.current
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let timeFormatter = DateFormatter()
        timeFormatter.calendar = Calendar(identifier: .gregorian)
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = TimeZone.current
        timeFormatter.dateFormat = "HH:mm:ss"

        func cleanTime(_ date: Date) -> String {
            let value = timeFormatter.string(from: date)
            return value.hasSuffix(":00") ? String(value.dropLast(3)) : value
        }

        var scheduleImports: [[String: Any]] = []

        for championship in championships.sorted(by: { $0.name < $1.name }) {
            for season in championship.seasons.sorted(by: { $0.displayName < $1.displayName }) {
                for stage in season.stages.sorted(by: { $0.startDate < $1.startDate }) {
                    if let selectedStage, stage !== selectedStage { continue }
                    let exportZone = stage.scheduleTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone.current
                    dateFormatter.timeZone = exportZone
                    timeFormatter.timeZone = exportZone
                    let events = stage.scheduleEvents.sorted(by: { $0.plannedStart < $1.plannedStart })
                    guard !events.isEmpty || selectedStage != nil else { continue }

                    let eventJSON: [[String: Any]] = events.enumerated().map { index, event in
                        var object: [String: Any] = [
                            "sourceRow": index + 1,
                            "date": dateFormatter.string(from: event.plannedStart),
                            "startTime": cleanTime(event.plannedStart),
                            "durationMinutes": event.plannedDuration,
                            "title": event.title,
                            "type": event.isRace ? "race" : "schedule",
                            "isRace": event.isRace,
                            "classShortNames": event.eventClasses.compactMap { $0.raceClass?.shortName }.sorted(),
                            "roleShortNames": event.eventRoles.compactMap { $0.role?.shortName }.sorted(),
                            "remind10Minutes": event.remind10Minutes,
                            "remind5Minutes": event.remind5Minutes,
                            "remind1Minute": event.remind1Minute
                        ]

                        if let groupID = event.groupID { object["groupID"] = groupID }
                        else { object["groupID"] = NSNull() }

                        if event.plannedDuration > 0,
                           let end = Calendar.current.date(byAdding: .minute, value: event.plannedDuration, to: event.plannedStart),
                           dateFormatter.string(from: end) == dateFormatter.string(from: event.plannedStart) {
                            object["endTime"] = cleanTime(end)
                        } else {
                            object["endTime"] = NSNull()
                        }

                        object["sourceParticipantsText"] = NSNull()
                        object["sourceOfficialsText"] = NSNull()
                        return object
                    }

                    scheduleImports.append([
                        "seriesName": championship.name,
                        "seasonName": season.displayName,
                        "seasonYear": season.year,
                        "stageName": stage.name,
                        "eventKind": stage.eventKind.rawValue,
                "timeZoneIdentifier": exportZone.identifier,
                        "events": eventJSON
                    ])
                }
            }
        }

        let exportedRoles = selectedStage.map { selected in
            roles.filter { role in selected.scheduleEvents.contains { $0.eventRoles.contains { $0.role === role } } }
        } ?? roles
        let exportedClasses = selectedStage.map { selected in
            classes.filter { value in selected.scheduleEvents.contains { $0.eventClasses.contains { $0.raceClass === value } } }
        } ?? classes
        let exportedCircuits = selectedStage.map { selected in circuits.filter { $0 === selected.circuit } } ?? circuits

        let root: [String: Any] = [
            "schemaVersion": 1,
            "generatedFrom": "Race Assistant export",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "referenceData": [
                "roles": exportedRoles.map { ["name": $0.name, "shortName": $0.shortName, "active": $0.active] },
                "raceClasses": exportedClasses.map { ["name": $0.name, "shortName": $0.shortName, "active": $0.active] },
                "circuits": exportedCircuits.map {
                    ["name": $0.name, "shortName": $0.shortName, "city": $0.city, "country": $0.country]
                }
            ],
            "scheduleImports": scheduleImports
        ]

        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
    }
}

private struct ExternalScheduleFile: Decodable {
    let referenceData: ExternalReferenceData?
    let scheduleImports: [ExternalScheduleImport]
}

private struct ExternalReferenceData: Decodable {
    let roles: [SeedRole]?
    let raceClasses: [SeedRaceClass]?
    let circuits: [SeedCircuit]?
}

private struct ExternalScheduleImport: Decodable {
    let eventKind: MotorsportKind?
    let seriesName: String
    let seasonName: String?
    let seasonYear: Int?
    let stageName: String
    let timeZoneIdentifier: String?
    let events: [SeedScheduleEvent]

    var asSeedScheduleImport: SeedScheduleImport {
        SeedScheduleImport(
            seriesName: seriesName,
            seasonName: seasonName,
            seasonYear: seasonYear,
            stageName: stageName,
            timeZoneIdentifier: timeZoneIdentifier,
            events: events
        )
    }
}

private enum ExternalScheduleError: LocalizedError {
    case stageNotFound(String)
    case invalidSchedule(String)

    var errorDescription: String? {
        switch self {
        case .stageNotFound(let value):
            return "Этап не найден: \(value)"
        case .invalidSchedule(let value):
            return value
        }
    }
}
