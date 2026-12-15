# Управление vcpkg-манифестом в CLion

Рабочая заметка для OrchLaunch. Проверено 15 декабря 2026 года по справке CLion 2026.3, официальным скриншотам и материалам релиза 2023.2.

## Окно Vcpkg

| Область | Что показывает |
| --- | --- |
| Слева | Экземпляры vcpkg, текущий режим и действия с репозиторием. Можно подключить существующий checkout или указать URL и каталог для клонирования, затем связать экземпляр с выбранными CMake-профилями. [Справка CLion](https://www.jetbrains.com/help/clion/package-management.html#install-vcpkg) |
| По центру | Поле поиска и дерево пакетов. В Manifest Mode есть сворачиваемые группы **Added** и **All**. **Added** показывает пакеты из `vcpkg.json`, а **All** даёт доступ к каталогу прямо из этого же окна. В строках видны имя и версия, у отфильтрованных групп — число совпадений. [Скриншот Added и All](https://resources.jetbrains.com/help/img/idea/2026.3/cl_vcpkg_installed_manifestmode.png), [скриншот поиска в Manifest Mode](https://blog.jetbrains.com/wp-content/uploads/2023/06/vcpkg_qt5_add.png) |
| Справа | Карточка выделенного пакета с именем, версией, описанием и действием. Для пакета из каталога в Manifest Mode показана кнопка **Add to vcpkg.json**. В Classic Mode карточка может показывать **Install**, triplet, статус установки и зависимости. [Карточка в Manifest Mode](https://blog.jetbrains.com/wp-content/uploads/2023/06/vcpkg_qt5_add.png), [карточка в Classic Mode](https://resources.jetbrains.com/help/img/idea/2026.3/cl_vcpkg_search.png) |
| Вкладка Console | Журнал команд и их вывода, с переходами между командами. Из уведомления об ошибке можно открыть вывод. В примере журнала CLion запрашивает каталог через `vcpkg search --x-json --x-full-desc`; это видимый вызов CLI, детали кэширования из него определить нельзя. [Консоль CLion](https://www.jetbrains.com/help/clion/package-management.html#investigate-console-output), [скриншот журнала](https://resources.jetbrains.com/help/img/idea/2026.3/cl_vcpkg_consletab.png) |

## Сценарии с манифестом

1. **Открыть или создать манифест.** CLion включает Manifest Mode, когда находит `vcpkg.json` в корне проекта. При переходе из Classic Mode диалог предлагает отметить установленные пакеты, которые следует перенести. После подтверждения CLion создаёт файл и добавляет выбранные записи. Версии в таблице диалога помогают опознать пакеты; семантику фиксации версий по этому скриншоту определить нельзя. [Справка о переходе](https://www.jetbrains.com/help/clion/package-management.html#switch-to-manifest-mode), [скриншот диалога](https://resources.jetbrains.com/help/img/idea/2026.3/cl_vcpkg_switchtomanifest_dialog.png)
2. **Найти и добавить.** Запрос сужает дерево, найденные фрагменты имени подсвечиваются. Выбор строки меняет карточку, а отдельное действие **Add to vcpkg.json** записывает зависимость. Поиск по имени без учёта регистра подтверждён JetBrains. Матчинг по описанию, по опечаткам и алгоритм ранжирования по этим материалам установить нельзя. [Описание поиска](https://blog.jetbrains.com/clion/2023/06/clion-2023-2-eap5-platformio-vcpkg-manifest-registers/#vcpkg-improvements), [пример добавления qt5](https://blog.jetbrains.com/wp-content/uploads/2023/06/vcpkg_qt5_add.png)
3. **Изменить несколько зависимостей.** В дереве есть множественное выделение. `Enter` добавляет выделенные пакеты в манифест, а `Alt+Delete` на Windows и Linux или `⌘⌫` на macOS запускает удаление. [Действия над несколькими пакетами](https://www.jetbrains.com/help/clion/package-management.html#install-remove-multiple-packages)
4. **Собрать и разобраться с ошибкой.** Связь с CMake проходит через `CMAKE_TOOLCHAIN_FILE` в выбранном профиле. У toolchain vcpkg есть собственный шаг установки зависимостей при конфигурации проекта. В CLion кнопка **Fix…** у ошибки о пропавшем пакете учитывает Manifest Mode; при нескольких кандидатах можно выбрать пакет. Для некоторых пакетов CLion также предлагает фрагмент CMake-кода из вывода vcpkg. [Интеграция CMake](https://www.jetbrains.com/help/clion/package-management.html#install-vcpkg), [Fix в Manifest Mode](https://blog.jetbrains.com/clion/2023/07/clion-2023-2-released/#vcpkg-update), [фрагмент CMake](https://www.jetbrains.com/help/clion/package-management.html#start-using-a-package), [Manifest Mode в vcpkg](https://learn.microsoft.com/en-us/vcpkg/concepts/manifest-mode)

## Версии и features

- Справка CLion прямо указывает, что окно пакетов пока не даёт выбрать конкретную версию. Колонка версии в каталоге и действия обновления репозитория не задают `version>=` или точный pin в манифесте. [Ограничение выбора версии](https://www.jetbrains.com/help/clion/package-management.html#browse-and-install-packages), [CPP-32366](https://youtrack.jetbrains.com/issue/CPP-32366)
- В изученных материалах JetBrains нет подтверждения отдельного редактора `features`, `default-features`, `builtin-baseline` или `overrides` в карточке vcpkg. Эти поля документированы Microsoft как часть JSON, поэтому их поддержку в vcpkg можно рассматривать независимо от интерфейса CLion. [Формат vcpkg.json](https://learn.microsoft.com/en-us/vcpkg/reference/vcpkg-json), [правила выбора версий](https://learn.microsoft.com/en-us/vcpkg/users/versioning)

## Что важно для OrchLaunch

- Главный ориентир — **Added** и **All** в одном браузере с общей строкой поиска. Это позволяет видеть состав манифеста и искать новые зависимости без смены экрана.
- Карточка пакета показывает описание, версию каталога и действие над выделенной строкой. Версию каталога, минимум или pin из манифеста и установленную версию стоит подписывать отдельно.
- Поиск (включая нечёткие совпадения по описанию), выбор features и настройка версии до записи можно сохранить как возможности OrchLaunch. От CLion здесь полезен сценарий просмотра и добавления, а детали версионирования задаёт сам vcpkg.
- Вывод установки и ошибки конфигурации понадобятся рядом с браузером, чтобы после изменения `vcpkg.json` можно было увидеть результат CMake.
