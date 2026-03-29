# Seed Image (Golden Disk)

Базовый образ Ubuntu — универсальный "золотой диск", из которого создаются рабочие VM.

## Принцип

Seed-образ содержит **только ОС и механизм первого запуска**. Никакого прикладного ПО,
ключей или секретов. Это позволяет:

- Собрать один раз, использовать многократно
- Безопасно хранить и передавать (нет секретов внутри)
- Обновлять приложения без пересборки образа (через SSH)

## Как формируется seed

### Шаг 1: Сборка autoinstall ISO (Docker)

```
scripts/cloud-init/autoinstall-user-data.yaml   — шаблон автоустановки Ubuntu
scripts/cloud-init/autoinstall-meta-data.yaml    — метаданные
scripts/iso/iso-builder.Dockerfile               — Docker-образ для xorriso
image-builder/max-debian-base/files/
  postinstall.sh                                 — пост-установочный скрипт
  max-firstboot.sh                               — скрипт первого запуска
  max-firstboot.service                          — systemd unit для первого запуска
```

Docker-контейнер:
1. Распаковывает официальный Ubuntu 24.04 live-server ISO
2. Подставляет в autoinstall-шаблон: SSH-ключ сборки, MAC-адреса, mgmt IP
3. Встраивает postinstall.sh, max-firstboot.sh, max-firstboot.service в `/cdrom/max-installer/`
4. Перепаковывает ISO с UEFI boot config для бесшумной установки

### Шаг 2: Установка Ubuntu во временной VM (Hyper-V)

`build-base-image.ps1`:
1. Создаёт временную Hyper-V VM (Gen 2, 4GB RAM, 32GB диск)
2. Загружается с patched ISO
3. Ubuntu устанавливается автоматически (~10-15 мин)
4. `late-commands` в autoinstall запускают `postinstall.sh`

### Шаг 3: postinstall.sh — подготовка к клонированию

Скрипт выполняется один раз во время установки:

- Устанавливает `max-firstboot.service` + `max-firstboot.sh`
- Настраивает SSH (key-only, без root, без форвардинга)
- Создаёт fallback сетевой конфиг (DHCP на все wired интерфейсы)
- Удаляет netplan-конфиги (содержат MAC-адреса сборочной VM)
- Отключает cloud-init
- Устанавливает пароль `max` для консольного доступа (для отладки)
- **Очищает machine-specific state** для клонирования:
  - `/etc/ssh/ssh_host_*` — SSH host keys (будут сгенерированы при первом запуске)
  - `/etc/machine-id` — будет пересоздан systemd при первом запуске
  - `/var/lib/dbus/machine-id` — симлинк на machine-id

### Результат

```
artifacts/
  max-ubuntu-base.vhdx   — золотой диск (~2-4 GB, динамический)
  max-ubuntu-base.json   — метаданные сборки
```

## Что внутри seed

| Компонент | Назначение |
|-----------|------------|
| Ubuntu Server 24.04 | Минимальная ОС |
| openssh-server | SSH-доступ для провижининга |
| sudo | Привилегированные команды |
| ca-certificates, curl | Загрузка пакетов |
| ufw | Базовый firewall (22/tcp) |
| max-firstboot.service | Применяет per-VM конфиг при первом запуске |
| systemd-networkd | Управление сетью (DHCP fallback) |
| Hyper-V daemons | Интеграция с Hyper-V (IP reporting и пр.) |

## Чего НЕТ внутри seed

- MAX messenger, xpra, openbox, nftables — устанавливаются через SSH (`vm/provision.sh`)
- SSH-ключи пользователя — передаются через MAXCFG диск
- Пароли xpra — передаются через MAXCFG диск
- Machine-specific hostname — устанавливается firstboot
- Конкретные MAC-адреса в сетевой конфигурации — настраиваются firstboot

## Per-VM конфигурация (MAXCFG)

При создании рабочей VM, `bootstrap.ps1` создаёт FAT32 VHDX (64MB) с меткой `MAXCFG`:

```
firstboot.env        — MAX_ADMIN_USER, MAX_HOSTNAME, MAX_NETWORK_MODE,
                       MAX_MGMT_IP, MAX_MGMT_PREFIX, MAX_MGMT_MAC
authorized_keys      — SSH публичный ключ администратора
xpra-password.txt    — Пароль для xpra-подключения
```

## Firstboot: что происходит при первом запуске VM

`max-firstboot.service` (oneshot, `ConditionPathExists=!/var/lib/max-firstboot.done`):

1. Ищет диск с меткой `MAXCFG` через `blkid`
2. Монтирует его read-only
3. Читает `firstboot.env`, `authorized_keys`, `xpra-password.txt`
4. Устанавливает hostname
5. Создаёт/настраивает пользователя, подкладывает SSH-ключ
6. Генерирует сетевые конфиги systemd-networkd:
   - `10-max-mgmt.network` — статический IP по MAC (приоритет выше)
   - `30-max-lan.network` — DHCP на все `en*/eth*/enx*` интерфейсы
7. Генерирует SSH host keys
8. Перезапускает networkd и sshd
9. Записывает `/var/lib/max-firstboot.done` — больше не запускается

## Что устанавливается через SSH (Layer 3)

После firstboot, `bootstrap.ps1` подключается по SSH и запускает `vm/provision.sh`:

```
vm/
  provision.sh        — установка пакетов и настройка сервисов
  start-max-box.sh    — runtime: firewall + xpra + MAX
  max-box.service     — systemd unit
  max-box.env.example — шаблон конфигурации
```

`provision.sh` устанавливает:
- MAX messenger (из `download.max.ru`)
- xpra (remote display)
- openbox (window manager для xpra)
- nftables (firewall)
- linux-tools-virtual, linux-cloud-tools-virtual (Hyper-V integration)
- Вспомогательные: dbus-x11, fonts-dejavu-core, xauth, locales

## Кеширование

- ISO кешируется в `downloads/_iso-cache/` по SHA256 хэшу входных данных
  (шаблон autoinstall + SSH-ключ + MAC-адреса). Если ничего не менялось — ISO не пересобирается.
- MAXCFG диск кешируется по сигнатуре (SSH-ключ + hostname + network mode).
  Если ничего не менялось — диск не пересоздаётся.
- Базовый VHDX в `state/vms/` кешируется по SHA256 хэшу файла из `artifacts/`.
  Если base image не менялся — не перекопируется.
