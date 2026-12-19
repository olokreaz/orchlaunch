# OrchLaunch — реализованное / запланированное

Реализованные возможности и планы развития. Тестовое покрытие включает
unit, интеграционные и e2e-тесты, в том числе реальные сессии LLDB/GDB.

## Направление развития

OrchLaunch развивается от Run/Debug Manager к **C/C++ Project Manager для Neovim**.
Цель — управление CMake-проектом, сборкой, зависимостями, тестами, запуском,
отладкой, индексацией и анализом производительности из Neovim.
Основой остаются существующие JSON-конфигурации `.orch`, CMake presets/File API,
toolchains, runner и интеграции с редактором.

### Согласованные направления

| № | Направление | Приоритет | Ожидаемый результат |
| --- | --- | --- | --- |
| 1 | CMake Cache Editor | P1 | Типизированные BOOL/STRING/PATH/FILEPATH, поиск, diff, откат черновика, применение и configure через UI. |
| 2 | CTest Explorer | P1 | Список/дерево тестов, labels, фильтры, запуск выбранных тестов и история результатов. |
| 3 | CMake Project View | P1 | Дерево CMake projects → targets → исходники → артефакты, переходы и действия над targets. |
| 4 | LLVM Profiling | P2 | `-ftime-trace` (дорогие translation units, шаблоны, заголовки, оптимизации), LLVM coverage (`llvm-profdata`, `llvm-cov`), диагностика ASan/UBSan/TSan с `llvm-symbolizer`, интеграции clang-tidy/clang-format. |
| 5 | Build Profiles Matrix | P1 | Матрица конфигураций, toolchains и архитектур, создание и безопасное переключение вариантов сборки. [План реализации и макеты UI](docs/build-profiles-matrix.md). |

**Пункт 5, Build Profiles Matrix — UI временно скрыт до пересмотра дизайна.** Общий
профильный контекст из Matrix служит основой для Cache Editor, Project View,
CTest и LLVM-интеграций.

### Дальнейшее развитие

- [ ] P2 CMake Trace / Profiling — время configure и дорогие операции CMake.
- [ ] P2 C++ Profiling — perf, heaptrack, valgrind.
- [ ] P2 SSH Toolchains — удалённая сборка и запуск.
- [ ] P2 Cross-compilation — host/target toolchains, sysroot и окружения.
- [ ] P3 CMake Graph — визуализация зависимостей между targets.
- [ ] P3 Build History — длительность и результаты сборок, причины ошибок, сравнение запусков.

### Глобальная конфигурация и CMake presets

- [x] Глобальные настройки OrchLaunch, общие UI-поля с completion, CMake Presets Workspace и клиентское ранжирование C/C++ completion. [План G1–G6](docs/presets-global-completion.md).

## Ядро (config/state/project)
- [x] Создание `.orch/` проекта (`project.create`), поиск вверх по дереву (`project.locate`)
- [x] Единое хранилище состояния (`state`) с загрузкой/перезагрузкой всех файлов
- [x] Фабрики конфигов (`config.*`): native/remote-debug/compound, toolchains, external tools, cmake settings
- [x] JSON сериализация/парсинг через встроенный `vim.json` (детерминированный pretty-print, сортировка ключей), load/stringify
- [x] Lua-литералы (`to_lua/from_lua`)
- [x] Разрешение переменных `${workspace}`, `${orch}`, путей и переменных окружения
- [x] Активная конфигурация в `stdpath("state")/orchlaunch/active.json` (не пишется в `.orch`)
- [x] Брейкпоинты проекта: условия, логпоинты, персистентность в `.orch/breakpoints.json`
- [x] CMake-профили (manual + preset-derived), миграция legacy `[cmake]` → профиль `Default`
- [x] CRUD профилей, `active`, импорт configure/build presets (`sync_cmake_profiles`)
- [x] Внутренняя реализация Build Profiles Matrix (UI скрыт, команда и пункт меню отключены)

## CMake (presets + File API + targets)
- [x] Дискавери CMakePresets.json/User + `include`, `visible/resolve` с наследованием
- [x] Раскрытие макросов `${sourceDir}`, `$env{}`, `$penv{}`, `${hostSystemName}` и др.
- [x] `has_compilers` — определяет, задаёт ли пресет компиляторы/toolchainFile
- [x] Инъекция toolchain-аргументов (пропускается, если пресет уже задаёт компиляторы)
- [x] Построение spec'ов: `configure_spec`, `build_spec(target)`, `install_spec`, `test_spec`
- [x] `source_dir()`/`binary_dir()`/`install_dir()` (учитывает configure preset + source_dir проекта)
- [x] CMake File API: `prepare_file_api`, `read_targets`, `load_targets`, кеширование + fallback на последний reply при падении reconfigure
- [x] File API toolchains и синхронизация compile commands для clangd, включая fallback через File API
- [x] Хранение путей артефактов по configuration для multi-config codemodel
- [x] `targets()`, `target(name)`, `find_target(name)` (ищет артефакт + файловый поиск)
- [x] Автосоздание native run-конфигураций для всех таргетов из File API (executable, static/shared/module/object, custom) с `build` в before-launch по умолчанию; у не-executable `target` пуст, сохраняется `runtime` (`runner.sync_target_configurations`)

## Запуск/Debug (runner)
- [x] `run(name, {mode=run|debug})`, `run_active`, `run_external_tool(name)`
- [x] Native run: разрешение target (путь или CMake target), before-launch до резолва таргета (build/install могут создать артефакт)
- [x] Before-launch: `build`, `install`, `external(tool)` в порядке; ошибка прерывает цепочку
- [x] Console modes: `embedded` (терминал), `hidden` (асинхронный notify по завершению), `none` (тихое завершение)
- [x] Compound: последовательный запуск дочерних конфигураций
- [x] Remote-debug: маршрутизация (только debug-режим), интеграция с nvim-dap
- [x] External tools: синхронный запуск через `vim.system`, sudo поддержка

## Debug (DAP)
- [x] Сменные бэкенды LLDB (`lldb-dap`/`lldb-vscode`) и GDB (`gdb --interpreter=dap`)
- [x] Launch (native) и attach (remote-debug: `host:port`, `pid`)
- [x] Нейтральный слой сессии: потоки, кадры, scopes, переменные, evaluate (async)
- [x] Панель: Continue/Pause/Step Over/In/Out/Restart/Stop/Toggle BP, авто-обновление по событиям
- [x] Брейкпоинты: toggle, условие, логпоинт, менеджер, персистентность
- [x] Реальные e2e: launch lldb+gdb, remote attach через `lldb-server`, условный брейкпоинт, контролы панели
- [x] Аудит этапа 1: пять находок закреплены регрессионными тестами (`tests/audit_regressions_test.lua`)
- [x] Remote-debug может сам поднять сервер (`server = "lldb-server" | "gdbserver"`): старт, ожидание порта, остановка с сессией
- [x] Нативная отладка в tmux: breakpoint, Step In/Over/Out, Continue до выхода, проверка через `--remote-expr`
- [x] Переход к записи конфигурации в `.orch` через `:OrchLaunchEdit configs <имя>`
- [x] Preflight `:OrchLaunchCheck` (инструменты + интеграции)

## UI (buffer-UI)
- [x] Конфигурации редактируются как обычные JSON-буферы: подсветка, фолдинг, undo, свои плагины (см. `README`/`DOCUMENTATION`)
- [x] Клавиатурный визуальный пикер (floating-список, `ui.picker = "visual"`, дефолт): выбор конфигураций, профилей/пресетов, target, тулчейнов, инструментов и меню `<leader>o`; `ui.picker = "select"` → `vim.ui.select`
- [x] `:OrchLaunchEdit <file> <entry>`, `:OrchLaunchNew`, `:OrchLaunchRunHere`
- [x] Virtual text в `run_configurations.json` (резолв исполняемого файла)
- [x] Панель отладчика делегируется nvim-dap-view / nvim-dap-ui (`:OrchLaunchDebugger`)

## Dependency management
- [x] Conan 2 и vcpkg: общий Dependency Workspace, поиск, редактирование manifest, версии, options/features, установка и граф зависимостей
- [x] Conan: выбор и создание `conanfile.txt` / `conanfile.py`, AST-редактирование literal requirements/default_options, просмотр динамических зависимостей через граф, сохраняемые host/build profiles и overrides
- [x] UI с NUI/native floats, preview и применение изменений, package-manager profiles и settings
- [x] Привязка workspace к source directory активного CMake-профиля

## Команды
- [x] `:OrchLaunch`, `:OrchLaunchCreateProject`, `:OrchLaunchReload`
- [x] `:OrchLaunchSelect`, `:OrchLaunchRun`, `:OrchLaunchDebug`, `:OrchLaunchEdit`
- [x] `:OrchLaunchToolchains`, `:OrchLaunchExternalTools`, `:OrchLaunchCMake`, `:OrchLaunchCMakeProject`
- [x] `:OrchLaunchImportCMakePresets`, `:OrchLaunchLoadCMake`, `:OrchLaunchExternalTool`
- [x] `:OrchLaunchDebugger`, `:OrchLaunchToggleBreakpoint`, `:OrchLaunchBreakpoint`, `:OrchLaunchLogBreakpoint`, `:OrchLaunchBreakpoints`, `:OrchLaunchClearBreakpoints`
- [x] `:OrchLaunchCheck`
- [x] Автозагрузка проекта при `DirChanged`, авто-регистрация команд

## Тесты
- [x] Unit + интеграционные: api_core, cmake_*, config_serialization, preflight, breakpoints
- [x] E2E: `e2e_cmake_test.lua` (presets → configure → targets → build → run → ctest → install), `e2e_runner_test.lua`, buffer-UI (edit/select)
- [x] Реальный debug: `e2e_debug_lldb_test`, `e2e_debug_backends_test`, `e2e_debug_attach_test`, `e2e_debug_breakpoints_test`, `e2e_debug_gdb_server_test`, `e2e_debug_remote_server_test`, `e2e_debug_remote_steps_test`
- [x] Функциональные в tmux: `tests/func/native_debug_run.sh` (Step In/Over/Out, Continue)

## Меню и клавиши (`menu.lua`)
- [x] Единое меню `setup_keymaps("<leader>o")`: запуск/отладка, выбор конфигураций, профилей и target, сборка, CTest, breakpoints, отладчик
- [x] Статусная строка `statusline()` (конфигурация · профиль · target) для lualine
- [x] Опциональное подключение клавиш через `setup_keymaps(prefix)` и statusline для lualine; плагин сам клавиш не назначает
- [ ] Проверка подписей which-key и lualine в тесте (сейчас проверено вручную в живом Neovim)
- [ ] Выбор клавиш и префикса через `opts`, а не захардкоженный `<leader>o`

## Не реализовано (планы)
- [ ] Заменить встроенный пикер (`orchlaunch.ui.picker`) на [nui.nvim](https://github.com/MunifTanjim/nui.nvim) + [nui-components](https://github.com/grapp-dev/nui-components.nvim) — тот же шов, вызовы не меняются
- [ ] Compound: stop-on-failure / continue-on-error, таймауты, параллельный запуск
- [ ] Console: более детальная телеметрия, захват вывода в буфер/log
- [ ] UI: автотесты на фокус и edge-cases пустых списков
- [ ] Документация: troubleshooting sshfs/permissions
- [ ] Операции package/workflow presets и их импорт в UI (discovery/resolution уже учитывает эти виды; импорт профилей — configure/build, `test_preset` поддерживается в настройках)
- [x] Инвалидация кеша targets при смене профиля и обновлении File API index; проверка совместимости CMakeCache при активации.
- [ ] Дополнительная проверка внешних изменений произвольных CMake include-файлов и toolchain inputs. [Build Profiles Matrix](docs/build-profiles-matrix.md)
- [x] Разрез `runner.lua` (1245 строк) на модули `runner/`: cmake, before, launch, targets, state, persist; публичный API сохранён
- [x] Опечатка в `type` объясняется понятно: плагин пишет `Unknown configuration type: X` на значении поля (закреплено тестом). Схемные строки `jsonls` (`oneOf` по `const`) остаются: их текст задаёт `jsonls`, а `const` нужен для подсказок полей
- [ ] Шаги (Into/Out) на remote-сессии проверены только для `lldb-server`, не для `gdbserver`

## Известные ограничения
- Требуются Neovim >= 0.10 и `vim.system` (JSON — встроенный `vim.json`)
- Отладка требует `nvim-dap` и адаптер (`lldb-dap`/`lldb-vscode` или `gdb` с DAP)
- Attach к чужому PID может блокироваться `kernel.yama.ptrace_scope=1`
- Remote-attach к `gdbserver` и `lldb-server` работает через клиент LLDB (lldb-dap); GDB-адаптер с `gdbserver` проверен e2e-тестом `e2e_debug_gdb_server_test.lua` (в песочницах с перехватом TCP-соединений тест может не пройти — окружение, не плагин)
- При `gdbserver` nvim-dap показывает служебную остановку до `main` (строка 0) и выводит `E474`/`switchbuf`-предупреждение; сессия работает, это поведение nvim-dap
- Поддерживается и проверяется только Linux. Windows и macOS не поддерживаются на данный момент (осознанное решение)
