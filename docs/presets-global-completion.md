# План развития UI, CMake Presets и Language Engine

Статус — G1–G6 реализованы и проверены. Продолжение [общего UI API](ui-workspace.md).

Цель — использовать один механизм ввода с completion в интерфейсах OrchLaunch,
создать полноценный редактор стандартных файлов CMake presets и поддержать
глобальную пользовательскую конфигурацию, включая политику C/C++ completion.

## Исходное состояние перед G1

| Компонент | Сейчас | Следующая задача |
| --- | --- | --- |
| `ui/surface.lua`, `ui/workspace.lua`, `ui/layout.lua` | Панели NUI/native floats, layout, focus, модальные диалоги | Общая форма с полями и настраиваемыми completion providers |
| `dependencies/path.lua`, `path_input.lua` | Completion путей и макросов по Tab, предпросмотр resolved path | Вынести общий provider и input в UI, поддержать пользовательские макросы и разные синтаксисы |
| `config.lua`, `completion.lua`, `completion/blink.lua` | Раскрытие макросов OrchLaunch и blink source для `.orch/*.json` | Единый каталог макросов, completion в JSON и UI, разные контексты полей |
| `presets.lua`, `profile_context.lua` | Discovery всех пяти типов presets, includes, inheritance, effective context | Исправить семантику resolver, сохранить происхождение каждого поля, добавить редактирование документов |
| `language_engine.lua`, `clangd.lua` | Встроенные defaults, setup overrides, project JSON, clangd integration | Глобальный слой и клиентская C/C++ completion policy |
| `state.lua`, `config.lua`, `schemas.lua` | Проектные JSON-файлы, атомарное сохранение и проверки | Отдельное глобальное хранилище и типизированное наследование настроек |

## 1. Глобальные настройки

Использовать `vim.fn.stdpath("config") .. "/orchlaunch"` по умолчанию. В обычной
конфигурации Neovim это `~/.config/nvim/orchlaunch`. Через `setup({
 global_config_dir = ... })` можно выбрать другой каталог, например общий для
нескольких NVIM_APPNAME. Тесты используют изолированный config root.

```text
stdpath("config")/orchlaunch/
├── settings.json         # UI, completion ввода, defaults
├── language_engine.json  # C/C++ и будущие language engines
├── toolchain.json        # локально установленные компиляторы и debugger
└── external_tools.json   # общие команды и инструменты

<project>/.orch/
├── cmake_settings.json   # профили конкретного проекта
├── language_engine.json  # overrides проекта
├── toolchain.json        # проектные toolchains и overrides
├── external_tools.json
├── run_configurations.json
└── breakpoints.json
```

Порядок наследования скалярных значений и объектов — встроенные defaults,
`setup()`, глобальный JSON, проектный JSON. Глобальный JSON автоматически
действует во всех проектах и вне проекта. `.orch` конкретного проекта
переопределяет только явно заданные значения, остальные наследуются.
Явно заданное `false` должно сохраняться, массивы заменяются целиком при
переопределении, пустой массив позволяет очистить список. Удаление проектного
переопределения автоматически возвращает глобальное значение. Для toolchains и external tools список объединяется
по имени, локальная запись с тем же именем имеет приоритет. Запись редактируется
в файле своего scope. Глобальные записи не копируются при сохранении проекта.
Относительные пути к инструментам вычисляются от каталога их файла,
`${workspace}` и `${sourceDir}` остаются контекстом текущего проекта.
Добавляется `${globalOrch}` для явной ссылки на глобальный каталог.

Предлагаемая команда `:OrchLaunchSettings` открывает глобальную конфигурацию
с разделами General, Toolchains, Language Engine, External Tools независимо
от текущего проекта. Проектные переопределения редактируются через существующие
команды и JSON-файлы `.orch`. В сведениях о текущем проекте можно просмотреть
effective value и происхождение параметра. Наследование выполняется автоматически
при загрузке, изменении настроек и смене проекта. Проектные команды и
JSON-форматы сохраняют совместимость. Для глобальных файлов регистрируются те же JSON Schemas.
Запись атомарная, с проверкой изменения на диске с момента загрузки.

## 2. Общий input и completion provider

В текущем редакторе пути для зависимостей уже есть завершение по `Tab`.
В `.orch/*.json` работает отдельный blink source. Объединить каталог переменных
и алгоритм дополнения путей, а рендеринг применить через общий `ui.input`.

Предлагаемая форма поля (Lua API):

```lua
workspace:input_field({
  label = "Build directory",
  value = "${cmake_dir}/build/",
  kind = "directory",
  dialect = "orch",
  context = profile_context,
  completion = {
    enabled = true,
    auto = true,
    providers = { "macros", "paths" },
    variables = { project_source = "sourceDir" },
  },
}, function(raw, resolved)
  -- raw — значение для JSON, resolved — путь для файлового API
end)
```

Provider возвращает текст вставки/диапазон, display label, описание,
категорию и при необходимости resolved value. Формы поддерживают имена
presets, enum, BOOL, строку, файл, каталог, окружение, списки и map.
Завершение по `Tab`/`Ctrl-Space`, опциональный автоматический вызов после
ввода символа. Native completion работает самостоятельно, адаптер blink
применяется в поддерживаемых полях по настройке. Одна подсказка за раз.
Фокус и lifecycle дочернего окна контролируются workspace.

Пример — при значении `${cmake_dir}/bla/f` сканировать каталог,
полученный раскрытием `${cmake_dir}/bla/`, показывать `foo_dir/` и
вставлять `${cmake_dir}/bla/foo_dir/`. Под строкой показывать абсолютный путь.
Обрабатываются пробелы, `~`, symlinks, скрытые файлы, относительные пути,
неизвестные переменные, редактирование в середине строки. Поддержка старых
`${cmakeroot}`, `${sourceDir}`, `${buildDir}`, `${conanfiledir}` сохраняется.
Разрешение и дополнение должны использовать одинаковый набор переменных.

Два синтаксиса:

- В OrchLaunch используются собственные макросы и алиасы, например
  `${cmake_dir}` для `sourceDir`.
- В CMake presets применяются стандартные `${sourceDir}`, `${fileDir}`,
  `${presetName}`, `$env{NAME}`, `$penv{NAME}` и остальные макросы,
  допустимые для выбранного поля и версии формата. Вариант `${cmake_dir}`
  представляется пользователю как `${sourceDir}`, если значение должно
  остаться переносимым в CMake. Синтаксис собственных макросов OrchLaunch
  нельзя записывать в стандартные CMake-файлы без преобразования.

## 3. CMake preset document model

До создания UI исправить resolver. Сейчас `presets.discover()` использует
`upsert` и объединяет записи с одинаковым именем по правилу последней записи.
`resolve_one()` сливает родителей в порядке обхода и допускает отсутствующего
родителя. Это не соответствует правилам CMake.

- Сохранить исходные документы, include graph, файл и JSON path каждого preset.
- `CMakePresets.json` содержит общие presets, `CMakeUserPresets.json` содержит
  локальные presets и неявно включает первый файл. Дубликат имени одного вида
  является ошибкой. Одинаковое имя разных видов допустимо.
- Соблюдать порядок `inherits`, при котором приоритет у первого родителя.
  `hidden`, `displayName`, `description` и имя имеют собственные правила.
  Проверять циклы, недоступного родителя, направления include, `condition`,
  null-значения cacheVariables/environment и допустимые макросы в include.
- Версионировать правила согласно `version` файла и версии выбранного CMake.
  Для `${fileDir}` учитывать версию исходного файла, в котором записан макрос.
  Схема берётся из установленного CMake, если доступна.
- Сохранить API discovery/resolve для runner и профилей, добавить структурную
  диагностику и API для исходных документов. При изменении preset обновлять
  cache, target discovery и effective profiles без потери run-конфигураций.

Сверять правила с [официальной документацией CMake presets](https://cmake.org/cmake/help/latest/manual/cmake-presets.7.html).

## 4. CMake Presets Workspace

Предлагаемая команда `:OrchLaunchPresets` и пункт **CMake Presets** в меню.
Модель и интерфейс строятся на общих `ui.workspace`/`ui.surface`/`ui.layout`
с теми же правилами навигации и фокуса, что у Dependency Workspace.

```text
 CMAKE PRESETS                      Project: engine/CMakeLists.txt
------------------------------------------------------------------------
 FILES / TYPE       | PRESETS                 | SELECTED: dev-clang
 CMakePresets.json  | > dev-clang             | Kind         Configure
 CMakeUserPresets   |   release              | Generator    Ninja
 Included files     |   base (hidden)         | Binary dir   ${sourceDir}/out/dev
                    |                         | Toolchain    ${sourceDir}/cmake/clang.cmake
 Configure          |                         | Build type   Debug
 Build              |                         | Inherits     base
 Test               |                         | Cache variables     [Enter]
 Package            |                         | Environment         [Enter]
 Workflow           |                         | Condition           [Enter]
------------------------------------------------------------------------
 Tab focus  / search  a add  e edit  y clone  d remove  p preview  w apply
```

Показывать все пять видов presets, в том числе hidden и недоступные по condition.
Показывать источник значения (local/inherited), raw и effective view, дерево
наследования, предупреждения и связи `configurePreset`. Configure fields
включают generator, architecture, toolset, binaryDir, installDir, toolchainFile,
cacheVariables, environment, condition; build fields включают configuration,
targets, jobs, cleanFirst; test/package/workflow имеют соответствующие поля
CMake. Имена связанных presets дополняются с учётом допустимости ссылки.
Сложные и неизвестные поля доступны в JSON-редакторе. Поля `vendor`, include,
version и неизвестные ключи сохраняются при изменении.

Создание и клонирование требуют выбрать исходный файл. Если `CMakeUserPresets.json`
не существует, его можно создать при Apply, с версией, поддерживаемой выбранным
CMake. До Apply данные остаются в черновике. Review показывает изменения по
файлам. Rename/delete проверяет ссылки и предлагает согласованное изменение
зависимых записей либо сообщает о недоступном для записи файле.

Сохранение проверяет исходные снимки, ошибки схемы и семантики, атомарно пишет
каждый изменённый JSON. Проверка реальным CMake (`cmake --list-presets=all`,
если поддерживается) выполняется в контексте исходного проекта с восстановлением
исходных файлов при ошибке проверки. Configure/build/test запускаются явными
действиями через существующий runner. Package/workflow добавляются с учётом
доступной версии CMake/CPack. Сохранение preset само по себе ничего не запускает.

## 5. C/C++ completion policy

Пример глобального `language_engine.json`, переопределяемого проектом:

```json
{
  "cpp": {
    "completion": {
      "enabled": true,
      "ranking": {
        "project_symbols": 100,
        "local_variables": 90,
        "class_members": 80,
        "standard_library": 50,
        "external_libraries": 30
      },
      "filters": {
        "namespaces": ["std::__detail"],
        "deprecated": false,
        "macros": true
      },
      "auto_include": true
    }
  }
}
```

`enabled` включает клиентскую политику OrchLaunch. При выключенной политике
используется стандартный completion engine пользователя. Числа задают веса,
которые масштабируются в score bonus и комбинируются с исходным fuzzy score
и `sortText`/score clangd. Это сохраняет точные совпадения и контекстную
релевантность. При необходимости можно добавить отдельный строгий режим групп.

Реализация в отдельном `completion/ranking.lua`: классификация, фильтрация,
веса, источник классификации. Адаптер blink применяется только к предложениям
clangd в C/C++ буферах через `transform_items`, используя per-item `score_offset`
в установленной версии blink. Следует сохранять исходные text edits, snippet,
resolve и server sort data. Пользовательская конфигурация blink компонуется
с адаптером. Не нужны изменения исходного кода clangd для базовой версии.

| Категория | Данные для классификации |
| --- | --- |
| `project_symbols` | Известная принадлежность декларации к исходному дереву проекта, индекс символов, пути заголовков |
| `local_variables` | Лексическая область и локальная декларация из текущего файла, LSP kind как дополнительный сигнал |
| `class_members` | Field/Method/Property и контекст обращения к члену |
| `standard_library` | Известное пространство `std::` или стандартный заголовок |
| `external_libraries` | Разрешённый путь декларации/заголовка к Conan/vcpkg, sysroot или внешним include roots |
| неизвестная | Нейтральная оценка и исходный порядок движка |

При пересечении признаков выбрать более конкретную категорию (local/member до
project, стандартная библиотека до generic external). Индекс и метаданные
кешируются по буферу/CMake-профилю, запросы LSP асинхронны, отдельного запроса
на каждое предложение быть не должно. Не делать вывод о происхождении только
по имени. Точное происхождение и лексическая область не гарантированы в
стандартном LSP CompletionItem, поэтому часть классификации эвристическая.

Фильтр namespaces работает по полностью известному namespace с границей `::`;
если namespace не определён, предложение остаётся. `deprecated: false` убирает
элементы с deprecated metadata. `macros: false` убирает только распознанные
макросы. clangd может отдавать macro как Function/Constant, поэтому жесткая
фильтрация всех макросов потребует дополнительной семантической информации
или расширения clangd. Идентификаторы верхнего регистра сами по себе не считаются
макросами.

`auto_include` использует штатный механизм clangd HeaderInsertion (`IWYU` или
`Never`) и принятие `additionalTextEdits` через completion engine. Приоритеты
существующего `.clangd` учитываются, пользовательские `.clangd` не
перезаписываются. Проверить, что при выключении запрещаются именно автоматически
добавляемые include, а другие необходимые LSP edits сохраняются.

Ссылки на API: [clangd Completion](https://clangd.llvm.org/config.html#completion),
[clangd score extension](https://clangd.llvm.org/extensions.html#code-completion-scores),
[blink sources](https://cmp.saghen.dev/configuration/sources),
[blink fuzzy sorting](https://cmp.saghen.dev/configuration/fuzzy),
[clangd completion rendering](https://github.com/llvm/llvm-project/blob/main/clang-tools-extra/clangd/CodeComplete.cpp).

## Порядок реализации и проверки

| Этап | Результат и проверка |
| --- | --- |
| G1 | Global store, schema, автоматическое наследование, merge/provenance, редактирование глобальных настроек и проектных overrides, переносимые пути. Unit: defaults, false, массивы, удаление override, конфликт записи, два проекта, отдельный NVIM_APPNAME. |
| G2 | Универсальный input с provider API, macro catalog и пути, интеграция Conan/vcpkg. Unit/UI: aliases, raw/resolved, пробелы, Tab/auto, вложенный фокус, native/NUI и optional blink. |
| G3 | Документы и канонический resolver CMake. Unit/e2e: оба файла, include, versions, duplicate, multiple inheritance, hidden/condition, null, отсутствующие родители, реальные `--list-presets`. |
| G4 | Presets Workspace с CRUD пяти видов, review/apply, rollback конфликта, запускаемыми presets. E2E: создать configure и build/test в двух файлах, сохранить, выполнить CMake и CTest, reopen. |
| G5 | Политика C++ completion и редактор Language Engine. Unit: веса, неизвестные категории, deprecated, namespaces, macro metadata. Реальный clangd + blink: предложения локальных/member/std/project/dependency, auto-include в обоих режимах, независимые настройки разных проектов. |
| G6 | Интеграция, документация и приёмка. Полный `make lint`, `make e2e`, регрессии новых областей, проверка UI в wide/narrow Neovim и отдельном тестовом профиле. |

Приёмка: `make lint` проходит без ошибок и предупреждений, `make e2e`
проходит Lua-тесты и функциональные тесты отладки в tmux. Дополнительно
проверены реальные configure/build/test/package/workflow presets, конфликт
сохранения, два проекта с глобальными настройками, C++ completion через
реальный clangd и адаптер blink, размеры workspace 120×40 и 60×20.
Происхождение символов и фильтрация макросов зависят от метаданных LSP;
неизвестные символы получают нейтральную оценку.

Каждый этап проверен и оформлен отдельным коммитом. Результат —
глобальная и проектная конфигурация, общие completion-enabled формы и
полноценный CMake Presets workspace, с настраиваемой политикой C++ completion.
