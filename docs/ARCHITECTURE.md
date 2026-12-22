# Архитектура снимка 050dff6

Один проект Xcode, конфигурации Debug и Release, языковой режим Swift 5. В RA-BOOT-04 обнаружены две схемы. Общие файлы схем и .xctestplan в снимке не отслеживаются.

| Схема и цель приложения | Unit | UI |
|---|---|---|
| Race Assistant | Race AssistantTests | Race AssistantUITests |
| Race Assistant Watch Watch App | Race Assistant Watch Watch AppTests | Race Assistant Watch Watch AppUITests |

iOS-приложение встраивает приложение Watch. В плане Watch аудита участвовали также обе цели тестов iPhone. CarPlay зарегистрирован в Info.plist как сцена iOS.

## iPhone и CarPlay

```text
Bundle JSON → SeedDataImporter ← выбранный файл расписания
                     ↓
SwiftUI ↔ AppModelContainer.shared.mainContext → экспорт JSON
                     ↕                         ↘
            CarPlaySceneDelegate         SchedulePresentation
              обзор и записи SC           ↓              ↓
                                   NotificationManager   PhoneWatchConnectivityManager
Журнал КСК → StewardReminderManager → UserNotifications              ↓
                                                          WatchConnectivity
```

[Race_AssistantApp](../Race%20Assistant/Race_AssistantApp.swift) создаёт интерфейс с общим контейнером SwiftData. При запуске задача заполняет справочники, применяет seed, восстанавливает связи, заполняет пустые расписания, настраивает классы и каталог трасс, синхронизирует напоминания КСК и отправляет выбранный этап.

ContentView управляет переходами через NavigationStack. Представления наблюдают данные через @Query, промежуточный выбор держат в @State. Формы меняют модели напрямую. SchedulePresentation вычисляет порядок событий и применяет фильтры. ShiftScheduleView и RaceControlView после сохранения обновляют производные данные. Пересчёт уведомлений и отправка на Watch распределены по обработчикам. Удаление этапа или смена участия через другую форму могут оставить прежние заявки.

[CarPlaySceneDelegate](../Race%20Assistant/CarPlaySceneDelegate.swift) выбирает рабочий, сегодняшний или предстоящий этап. Показывает обзор, расписание по дням и схему. Таймер обновляется раз в секунду. Команды SC меняют записи той же базы после проверки роли, гонки и периода. При ошибке записи выполняется rollback. Маршрут к трассе открывается с iPhone. Выбор этапа на разных экранах расходится, в том числе у границы суток.

## Передача на Watch и уведомления

```text
iPhone → updateApplicationContext + sendMessage при доступности
            ↓
WatchConnectivityManager → кэш UserDefaults → SwiftUI и WatchNotificationManager
            ↓
ACK → sendMessage либо transferUserInfo → iPhone
    → токен не совпал с pendingSyncToken → игнорировать ACK
    → токен совпал → завершить ожидание
                    ├─ notificationsAllowed == true → снять резерв 10/5/1 для событий пакета
                    └─ иначе → оставить резерв
```

PhoneWatchConnectivityManager.sendPreferredStage отдаёт предпочтение КСК с открытыми инцидентами сегодня, затем рабочему, сегодняшнему или предстоящему этапу. Передаётся один снимок. При отсутствии этапа отправляется stageAvailable=false. При относящемся к роли красном флаге список событий очищается.

NotificationManager планирует местные сигналы старта и предварительные напоминания за 10/5/1 минут. Для КСК действуют StewardReminderManager и StewardNotificationRouter. На Watch собственный менеджер планирует локальные напоминания.

Watch передаёт в ACK токен пакета в поле `scheduleAcknowledged`, признак `notificationsAllowed` и число ожидающих заявок с префиксом `raceassistant-watch-` в `notificationCount`. Разрешение считается действующим при статусе `.authorized` или `.provisional`. При доступной связи Watch использует sendMessage, при ошибке отправки или отсутствии связи — transferUserInfo.

На iPhone мгновенный запрос `requestSchedule == true` обрабатывается отдельно от ACK. Для обоих каналов подтверждения требуется строковый `scheduleAcknowledged`, совпадающий с текущим `pendingSyncToken`. При совпадении iPhone запоминает статус разрешения, время и счётчик, завершает ожидание и очищает токен и список идентификаторов. Только при `notificationsAllowed == true` он снимает ожидающие напоминания за 10/5/1 минут по сохранённым `pendingNotificationIDs` событий отправленного пакета. Сигналы в момент старта эта ветка не снимает. Отсутствующий или некорректный признак разрешения трактуется как false. Значение `notificationCount` не влияет на снятие резерва.

ACK подтверждает обработку сообщения, но не гарантирует постановку каждой заявки или доставку. Повторный пакет может быть подтверждён без пересчёта. См. RA-AUD-015 в [аудите](audits/RA-BOOT-04.md).

## Автономность

Хранилище, расчёт расписания, работа с локальными файлами, SC, КСК и локальные уведомления не требуют сервера проекта. Watch читает последнюю копию без телефона, изменения поступают с iPhone. CarPlay требует телефон. Внешние карты, сайты и облачные файлы могут требовать сеть. [Модель данных](DATA_MODEL.md) описывает границы импорта и восстановления.
