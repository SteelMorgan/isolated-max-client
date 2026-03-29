# Docker-based Patched Debian Base Builder

Этот каталог теперь содержит рабочий базовый pipeline для подготовки `artifacts/max-debian-base.vhdx`.

## Как это работает

1. Windows-скрипт скачивает официальный Debian cloud image в формате `qcow2`.
2. Docker-builder запускается локально на Windows-хосте.
3. Внутри builder-контейнера образ Debian патчится offline через `virt-customize`.
4. В образ встраиваются:
   - `openssh-server`
   - `sudo`
   - `hyperv-daemons`
   - DHCP-конфиг для `systemd-networkd`
   - `max-firstboot.service`
   - `max-firstboot.sh`
5. После этого patched `qcow2` конвертируется в `vhdx`.
6. Готовый артефакт складывается в `artifacts/max-debian-base.vhdx`.

## Что запускать на Windows

Из корня проекта:

```bat
build-base-image.bat
```

Или напрямую:

```powershell
.\scripts\hyperv\build-base-image.ps1
```

## Что требуется

- Docker на Windows-хосте
- доступ в интернет для скачивания исходного Debian-образа и пакетов внутри builder-контейнера
- достаточно свободного места в `downloads/`, `artifacts/` и Docker storage

## Важное ограничение

Builder использует `docker run --privileged`, потому что `libguestfs` и `virt-customize` должны модифицировать guest image offline.

## Результат

На выходе должны появиться:

- `artifacts/max-debian-base.vhdx`
- `artifacts/max-debian-base.json`

После этого обычный Hyper-V installer сможет использовать этот VHDX как базовый образ.
