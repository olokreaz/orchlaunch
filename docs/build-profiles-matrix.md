# Build Profiles Matrix

Статус: этапы M1–M5 реализованы, UI временно скрыт до пересмотра дизайна. Пятый пункт [дорожной карты](../FUTURES.md).

## Цель и границы первой версии

Управлять вариантами сборки C/C++ проекта из одного окна. Пользователь выбирает
исходный проект, компилятор/toolchain, конфигурацию сборки и архитектуру,
видит доступные сочетания и одним действием активирует нужный профиль.
Configure, Build, Clean, Install, CTest, Run/Debug и clangd используют одну
и ту же выбранную конфигурацию. При возврате к уже настроенному варианту
можно продолжить работу с его существующими артефактами.

Первая версия рассчитана на локальные Linux toolchains, ручные профили и
CMake presets, включая single-config и multi-config генераторы. Архитектуру
задаёт реально настроенный компилятор, toolchain file или preset. Полноценная
настройка SSH, host/target toolchains и sysroot относится к следующему этапу
дорожной карты. Санитайзеры и LLVM profiling впоследствии смогут добавлять
свои варианты профилей через тот же механизм.

## Что уже есть и что требуется изменить

| Модуль | Текущее поведение | Работа для Matrix |
| --- | --- | --- |
| `state.lua`, `config.lua` | CRUD, один активный профиль, legacy-миграция, JSON | Разрешение произвольного профиля, проверка и транзакция сохранения/активации |
| `presets.lua` | Импорт, наследование, макросы, toolchain arguments | Получение эффективных осей и проверка связей configure/build/test |
| `cmake.lua` | Спецификации команд и File API для активного профиля | Общий контекст, выбор реальной конфигурации, проверка совместимости каталога |
| `runner/cmake.lua`, `runner/targets.lua`, `runner/launch.lua` | Build/Test/Run и асинхронные цепочки | Зафиксировать контекст операции и исключить смешение профилей |
| `clangd.lua`, `language_engine.lua` | Синхронизация после `OrchLaunchCMakeSynced` | Синхронизация при переходе к существующей сборке, учёт выбранного config |
| `select.lua`, `commands.lua`, `menu.lua` | Пикер профилей, JSON-редактор, statusline | Матрица, быстрый выбор, единая активация всех точек входа |
| `dependencies/workspace.lua`, `dependencies/widgets.lua`, `dependencies/theme.lua` | Панели, фокус, поиск, NUI/native floats | Использовать пригодные UI-компоненты и общие принципы навигации |

Сейчас `cmake.binary_dir()` и большинство функций CMake читают глобальное
активное состояние. Для отображения всех строк потребуется вычисление
эффективного контекста без временного переключения профилей. Async build/test
создают следующие process spec после завершения предыдущего шага, поэтому
смена профиля посреди цепочки сейчас может изменить её параметры. File API
уже хранит `artifacts` по configuration, но выбор использует `build_type` и
может упасть обратно на первый артефакт. Это надо исправить до выпуска Matrix.

## Как будет выглядеть интерфейс

Первоначальный дизайн предусматривал команду `:OrchLaunchBuildProfiles` и пункт **Build Profiles** в
меню `<leader>o`. Эти точки входа отключены. Существующие `:OrchLaunchSelectProfile` (быстрый поиск) и
`:OrchLaunchCMake` (редактирование JSON) остаются доступными.

Пример основного окна для одного CMake project. Строки объединяют toolchain,
архитектуру и generator. Столбцы представляют конфигурации сборки, подробности
ячейки показываются справа.

```text
 BUILD PROFILES                                  Active: Clang / Debug
 Project: engine/CMakeLists.txt       / Filter       Source: All [s]
------------------------------------------------------------------------
 TOOLCHAIN / ARCH          Debug      Release    RelWithDebInfo | DETAILS
 > Clang / x86_64          ● Ready    Ready      + Create       | Clang Debug
   Ninja                                                       | Manual
   GCC / x86_64            Ready      New        + Create       | Generator Ninja
   Ninja                                                       | Compiler clang++
   Clang / aarch64          New        + Create   + Create       | Arch x86_64
   Ninja                                                       | Build dir
   Clang / x86_64          Ready      Ready      + Create       | build/clang-x86_64-debug
   Ninja Multi-Config                                          | CTest available
                                                               | Configure: OK
------------------------------------------------------------------------
 Enter Activate   a Add   m Generate   e Edit   y Clone   d Remove
 s Source         / Search  Tab Focus  c Configure  b Build  t Test
 L Output         R Refresh   ? Help   q Close
```

- `h/j/k/l` или стрелки перемещают курсор, `Enter` активирует профиль либо
  открывает создание отсутствующей ячейки. Просмотр ячейки не меняет active.
- `s` выбирает исходный CMake project, `/` фильтрует имена, toolchains,
  архитектуры и presets. `Tab` переводит фокус между матрицей и подробностями.
- В одной ячейке может оказаться несколько профилей, например разные presets
  с одинаковыми осями. Показываем количество и даём выбрать конкретный профиль.
  Профили с неизвестными осями видны как `Auto`/`Unknown`.
- Подробности показывают имя, происхождение (manual/preset), эффективные
  компиляторы и версии, generator, build configuration, source/build/install
  paths, configure/build/test presets, причины ошибок, свежесть File API,
  наличие compile commands. Переменные окружения отображаются по именам,
  значения доступны при явном редактировании.
- Состояния `New` (ещё не сконфигурирован), `Ready` (совместимый cache/reply),
  `Needs configure`, `Conflict`, `Unavailable`, `Configuring`, `Building`,
  `Testing`, `Failed`, `Cancelled`. Активный профиль имеет отдельный маркер.
  Состояние `Ready` не обещает наличия собранного executable.
- `c/b/t` работают с выбранной ячейкой после явной активации по подтверждению,
  если она ещё не активна. Вывод и отмена через существующий runner/terminal.
- На узком экране матрица превращается в список с теми же полями, детали
  открываются под списком или по `Tab`. Работает с клавиатуры, в цветовой схеме
  пользователя и с native floats при отсутствии NUI.

### Создание нескольких профилей

`m` открывает форму генерации. Пользователь выбирает source, настроенные
toolchains, configurations (Debug, Release, RelWithDebInfo, MinSizeRel или
произвольная строка), допустимые архитектуры и generator. За основу можно
взять существующий manual-профиль. Выбор нескольких осей строит preview.

```text
 GENERATE PROFILES                      Project: engine
 Toolchains      [x] Clang   [x] GCC
 Configurations  [x] Debug   [x] Release   [ ] RelWithDebInfo
 Architecture    [x] x86_64 (native)
 Generator       Ninja
 Build root      ${sourceDir}/build

 NAME                    BUILD DIRECTORY                 RESULT
 Clang-x86_64-Debug      build/clang-x86_64-debug          Create
 Clang-x86_64-Release    build/clang-x86_64-release        Create
 GCC-x86_64-Debug        build/gcc-x86_64-debug            Already exists
 GCC-x86_64-Release      build/gcc-x86_64-release          Create

 3 new profiles · 1 existing     w Apply   Esc Cancel
```

Генерация создаёт обычные профили в `.orch/cmake_settings.json`. Пользователь
может исключить отдельные строки, изменить имена и пути до сохранения. Повтор
с теми же параметрами идемпотентен, совпадающие профили показываются в preview.
Коллизии имён и несовместимых каталогов надо разрешить до `w`. Apply сохраняет
пакет профилей, configure запускается отдельной командой. При ошибке записи
возвращаются исходные профили и active, черновик остаётся в форме. `d` удаляет
запись профиля после подтверждения, если он активен — предлагает другой,
содержимое build directory остаётся доступным для последующего использования.
Preset-профили импортируются существующим механизмом, доступные сочетания
строятся из самих presets. Для создания независимого manual-варианта из
пресета нужна явная операция с preview эффективных параметров.

## Модель данных и правила разрешения

Единый источник конфигурации — `cmake.profiles` в существующем
`.orch/cmake_settings.json`. Matrix является представлением этих записей и
CMake metadata. Формат для новых manual-профилей (пример):

```json
{
  "cmake": {
    "active": "Clang-x86_64-Debug",
    "profiles": [
      {
        "name": "Clang-x86_64-Debug",
        "source_dir": "${workspace}/engine",
        "toolchain": "Clang",
        "generator": "Ninja",
        "build_type": "Debug",
        "build_dir": "${sourceDir}/build/clang-x86_64-debug"
      }
    ]
  }
}
```

Архитектура выводится из выбранного toolchain, preset/toolchain file и
подтверждается фактическими данными CMake, когда доступны. Если отсутствует
надёжная информация, показываем `Unknown`. Для native toolchain допустима
явная отметка native, для cross-варианта нужен действительно настроенный
компилятор/target/sysroot. При необходимости добавим опциональные поля в
существующие schemas и LuaCATS types после проверки способа их передачи CMake.
Старые JSON, неизвестные поля, ручной CRUD и импорт сохраняют совместимость.
Состояние build/configure не пишется в проектный JSON. Для первой версии
достаточно восстановить его из cache, File API и runtime результатов операций.

Предлагаемый внутренний контракт — разрешение контекста для конкретного
профиля без мутации active. Контекст содержит root, profile name, source,
binary/install directories, generator, effective toolchain/compilers,
configure/build/test preset и configuration, окружение, аргументы команд.
Действующие функции можно расширить необязательным context с совместимым
default active. Matrix, runner и File API используют один resolver.

### Presets и multi-config

- Configure preset задаёт свою source context, binaryDir, generator,
  cacheVariables, toolchainFile. Ручные поля, игнорируемые существующей
  `configure_spec`, показываются как переопределённые. Эффективные значения
  выводятся после наследования и раскрытия макросов.
- Build/test preset должен ссылаться на совместимый configure preset; его
  `configuration` учитывается при выборе эффективного build/test config.
  Если оси нельзя определить однозначно, показать конфликт или запросить
  выбор, учитывая фактический codemodel.
- Для single-config генератора разные build types/компиляторы/архитектуры
  по умолчанию получают разные build directories. Для multi-config несколько
  configurations могут совместно использовать один совместимый configure
  context и каталог. Build/install/test и target artifacts выбирают точную
  configuration, compile commands выбираются для clangd по тому же правилу.
- Учитываются ручные `configure_args`, определения и переменные окружения,
  влияющие на итоговую конфигурацию. Проверка несовпадения не должна выдавать
  предполагаемые значения за фактические данные CMake.

### Изоляция сборок

Для каждого профиля проверяем source/build directory (включая canonical path
и symlinks), generator, toolchain/compiler identity, architecture и параметры
configure. Совместное использование допустимо для совпадающего configure
context, в частности multi-config. Если в каталоге обнаружен несовместимый
CMakeCache, показываем `Conflict`, предлагаем новый путь либо отдельную явную
операцию переинициализации. Смена компилятора в существующем cache должна
быть обнаружена до запуска CMake. Готовность cache определяется по реальному
состоянию, включая изменение configuration inputs, насколько это позволяет
доступная информация. При внешнем configure обновляем данные по свежести
File API index и cache. Fallback на предыдущий reply маркируется как устаревший.

## Активация и выполнение

1. Разрешить выбранный профиль и проверить, что запись по-прежнему существует,
   нет конфликтов, проект и инструменты доступны. Старая конфигурация остаётся
   активной до успешного сохранения выбранного значения.
2. Если идёт configure/build/test/before-launch или активна сессия Run/Debug,
   переключение в первой версии блокируется с понятной причиной. Завершение
   или отмена текущей операции освобождает переключение. Все асинхронные
   callbacks дополнительно сверяют operation/project context, в том числе
   при reload и DirChanged.
3. После активации обновить statusline, target list, CMake/preset caches,
   динамические переменные и working directories. Проверить доступность
   выбранного run target в новом проекте/configuration. При отсутствии
   предложить выбрать другой target, сохраняя пользовательский run config.
4. Если есть совместимый File API reply и compile database, загрузить их
   без configure. Синхронизировать clangd существующим механизмом
   `OrchLaunchCMakeSynced`, учитывая отключённый language engine sync. Если
   данных ещё нет, показать необходимость Configure; старые данные другого
   профиля не должны считаться данными нового.
5. Build/Test/Run используют зафиксированные process specs и не смешивают
   конфигурации между шагами. Before-launch build может настроить новый
   каталог, затем разрешает артефакт именно этого контекста. При ошибке или
   отмене вывод/состояние принадлежат запущенному профилю.
6. Conan и vcpkg должны получать source из активного профиля, как сейчас.
   Их собственные install profiles остаются доступными в Dependency Workspace.
   Автоматическое сопоставление host/build profiles и triplets планируется
   вместе с расширенной поддержкой toolchains, без неявной установки пакетов.

## Этапы реализации

| Этап | Задачи | Результат |
| --- | --- | --- |
| M1. Контекст и совместимость | Resolver без переключения active, сопоставление preset/configuration, validation, fixtures single/multi-config | Любой профиль можно вычислить независимо и получить правильные пути/аргументы |
| M2. Безопасное переключение | Единая операция активации для старых и новых entry points, cache identity, lifecycle guard, target/clangd refresh | Цепочка Build → Run/Debug/Test обращается к одному варианту сборки |
| M3. Matrix UI | Read-only модель матрицы, команда, focus/filter, details/status, activation и actions | Можно увидеть все имеющиеся профили и быстро переключиться |
| M4. Редактирование и генерация | Add/Clone/Edit/Remove, preset import, preview/validation пакетного создания | Можно настроить четыре и более варианта из одного UI, с сохранением JSON |
| M5. Интеграция и приёмка | Ошибки, narrow layout, docs, statusline, unit/e2e и tmux-сценарии | Готовая первая версия, используемая в реальном C/C++ проекте |

Начальный рабочий срез M1 — профильный resolver для двух manual-профилей с
разными `source_dir`, `toolchain`, `build_type`, `build_dir`, затем preset и
multi-config. До построения UI проверить точность resolved context и отсутствие
побочных изменений active. M1 и M2 подготавливают общую инфраструктуру также
для CMake Cache Editor, Project View и CTest Explorer.

### Реализация M1–M5

- [x] `profile_context.lua`: `cmake.resolve_profile(name | profile | nil)`
  возвращает собственные source/build/install directories, toolchain,
  resolved presets, конфигурацию, generator, запрошенные компиляторы и
  архитектуру (если задана), окружение и диагностические
  сообщения, без изменения активного профиля.
- [x] `configure_spec(ctx)`, `build_spec(target, ctx)`, `install_spec(ctx)` и
  `test_spec(ctx)` принимают готовый контекст; вызовы без него используют active.
  Макросы Run/Debug также получают эффективную конфигурацию из resolver.
- [x] Проверка связей configure/build/test presets, hidden/condition и выбор соответствующего
  File API артефакта при известной конфигурации.
- [x] `tests/profile_context_test.lua`: два независимых manual-профиля,
  настоящий configure/build/CTest с Clang/GCC, наследуемые presets и реальная
  Ninja Multi-Config сборка с проверкой артефактов Debug/Release.
- [x] M2: `profiles.lua` проверяет source/generator/compiler/configuration по
  CMakeCache, блокирует переключение во время процесса, сохраняет active и
  синхронизирует File API и clangd. Async-цепочки проверяют профильный контекст.
- [x] M3: `profile_matrix.lua` и `ui/profile_matrix.lua` реализуют матрицу,
  фильтрацию, выбор проекта, подробности и вызовы существующего runner.
- [x] M4: preview генерации, выбор включённых строк, редактирование имени и
  каталога, импорт, клонирование и удаление. `state.save_cmake()` сохраняет
  изменения одной транзакцией с проверкой внешнего изменения файла.
- [x] M5: состояния операций, проверка устаревшего CMakeLists/File API,
  документация, тесты контекста, активации, матрицы, генерации и e2e-сценарий
  Clang/GCC × Debug/Release с реальными сборками, CTest и compile commands.

Полная идентификация всех внешних CMake inputs и автоматический host/target
cross-toolchain discovery остаются направлениями дальнейшего развития.
Первая версия выводит архитектуру из заданного target/processor или preset;
для неизвестной архитектуры используется Unknown.

## Проверки и критерии завершения

- Unit: resolver нескольких профилей без мутации active, effective values
  для наследуемых presets, macro/env expansion, отсутствующая toolchain,
  неверные preset links, конфликт имён/путей, одинаковые оси разных профилей,
  idempotent preview/apply, неудачное сохранение и legacy roundtrip.
- E2E: fixture с исполняемым target и CTest. Сгенерировать Clang/GCC ×
  Debug/Release, настроить каждый доступный вариант, проверить compiler,
  сборку и запуск, затем вернуться к первому без повторной конфигурации при
  активации. Проверить точный выбранный артефакт, CTest и clangd compile
  commands, в том числе Ninja Multi-Config с общим каталогом.
- E2E: два source projects с одноимённым target; смена профиля во время
  асинхронной цепочки, отказ/отмена операции, reload проекта, внешнее изменение
  cache, несовместимый reused build directory, fallback после ошибки CMake.
- UI: навигация, фильтр, пустая матрица, создание и preview, коллизии, отказ
  записи, переход в JSON-редактор, закрытие/повторное открытие, узкий terminal.
- Использовать существующие `tests/cmake_profiles_test.lua`,
  `cmake_preset_sync_test.lua`, `cmake_target_test.lua`, `clangd_e2e_test.lua`,
  `e2e_cmake_test.lua` и harness для регрессий, добавить проверки новых
  сценариев. `make lint`, `make test`, `make e2e` в изолированном OrchLaunch
  окружении по `CLAUDE.md`.

Готовность определяется пользовательским сценарием: создать матрицу, активировать
Debug, собрать и запустить программу, выбрать Release с другим компилятором,
запустить тесты, вернуться к Debug и отладить правильный бинарник с корректной
индексацией clangd. После перезапуска Neovim профили и active восстанавливаются,
а их статусы подтверждаются состоянием каталогов сборки.
