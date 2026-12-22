# Сборки и проверки

## Воспроизведение RA-BOOT-04

Команды выполняются из корня проекта на macOS с выбранным Xcode и установленными runtime. В аудите использовались Xcode 27.3 (27C47), SDK 27.3, симуляторы iOS и watchOS 27.2. Минимум unit-целей 26.5 выше минимума приложений. Проверьте схемы и пару локально.

```sh
xcodebuild -project 'Race Assistant.xcodeproj' -list
xcrun simctl list devices available
xcrun simctl list pairs
```

В одном сеансе zsh укажите UDID из списка. Для второй команды нужен UDID часов в доступной паре. В аудите первый прогон шёл на несопряжённом iPhone 18 Pro, второй на Apple Watch Series 12 (46 мм) в паре с iPhone 18 Pro Max.

```sh
phone_id='UDID_IPHONE'
watch_id='UDID_WATCH'
results_dir=$(mktemp -d)
run_race_assistant_plan() {
  local scheme_name="$1" device_id="$2" output_dir="$3" action
  for action in build-for-testing test-without-building; do
    xcodebuild -project 'Race Assistant.xcodeproj' -scheme "$scheme_name" \
      -configuration Debug -destination "id=$device_id" \
      -derivedDataPath "$output_dir" -parallel-testing-enabled NO \
      -enableCodeCoverage YES "$action" || return $?
  done
}
run_race_assistant_plan 'Race Assistant' "$phone_id" "$results_dir/phone"
run_race_assistant_plan 'Race Assistant Watch Watch App' "$watch_id" "$results_dir/watch"
```

Запускайте планы независимо даже при сбое тестов телефона. Для каждого сохраните код выхода, сведения об окружении и результат из Logs/Test соответствующего каталога. Для просмотра покрытия используйте `xcrun xccov view --report --json "$result_bundle"`, где result_bundle указывает на конкретный .xcresult. Не публикуйте необработанные логи с локальными данными.

## Результаты снимка 050dff6

Обе build-for-testing завершились с кодом 0. Собраны все шесть целей. Оба test-without-building вернули 65. Числа ниже относятся к разным методам в смешанном плане Watch.

| Цель | Успех | Сбой | Пропуск |
|---|---:|---:|---:|
| Race AssistantTests | 24 | 3 | 0 |
| Race AssistantUITests | 3 | 0 | 0 |
| Race Assistant Watch Watch AppTests | 1 | 0 | 0 |
| Race Assistant Watch Watch AppUITests | 3 | 0 | 0 |

Первый план содержит только две строки iPhone, второй повторяет их. Складывать планы нельзя. Итого 31 успешный из 34. Watch example() не содержит утверждений. Покрытие приложения iPhone в первом прогоне 17,1%, Watch в смешанном 6,9%. Подробности и повторные конфигурации приведены в [аудите, §7](audits/RA-BOOT-04.md).

Все три отрицательные проверки получили true в обоих планах (RA-AUD-004).

- [ParticipationTests](../Race%20AssistantTests/ParticipationTests.swift) · legacyOfficialAndClassWithoutRole — осмотр без назначения роли.
- [ParticipationTests](../Race%20AssistantTests/ParticipationTests.swift) · athleteRequiresSelectedClassAndSpectatorIsExplicit — тренировка без выбранных классов.
- [Race_AssistantTests](../Race%20AssistantTests/Race_AssistantTests.swift) · workFiltersExcludeUnassignedActivities — уведомление о награждении без назначения.

Контракт фильтрации требует решения владельца. Сравнивайте новые результаты по именам и причинам сбоев.

## Сценарии для проверки затронутых функций

- На тестовой копии сравнить этапы, фактические времена, SC, КСК, участие и правки до и после повторного, пустого, старого и ошибочного импорта. Проверить одноимённые этапы, откат и перезапуск. Экспорт расписания не восстанавливает всю базу.
- Проверить время около полуночи, смену зоны, секунды, последний день и переход через красный флаг. Сопоставить отображение и время фактического сигнала.
- На физической паре iPhone и Watch проверить выбор этапа, отключение, перенос, удаление, потерю связи, восстановление, ACK, пропуски и дубли сигналов. Сравнить кэш после перезапуска и после очистки.
- В автомобиле проверить CarPlay, подключение, смену дня, выбор этапа и сохранение команд SC. Отдельно проверить минимальные ОС и условия распространения.

Успешный запуск в симуляторе не доказывает прохождение этих сценариев, доставку ОС или реальный обмен данными.
