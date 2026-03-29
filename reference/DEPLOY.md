# Развёртывание минимальной Hyper-V VM (self-max-client)

Создаёт пустую Ubuntu 24.04 VM с SSH-доступом. Без Docker, без прикладного ПО.

## Параметры VM

| Параметр | Значение |
|----------|----------|
| ОС | Ubuntu Server 24.04 LTS |
| CPU | 1 ядро |
| RAM | 2 GB |
| Диск | 20 GB (динамический VHDX) |
| Сеть (LAN) | DHCP через external Hyper-V switch |
| Сеть (mgmt) | 192.168.251.2/24 (статика, internal switch) |
| Хост mgmt IP | 192.168.251.1 |
| SSH пользователь | `sandbox` |
| Аутентификация | Только по ключу (пароль отключён) |
| Firewall | Только 22/tcp (SSH) |

## Пререквизиты (Windows-хост)

1. **Hyper-V** включён (`Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All`)
2. **Docker Desktop** запущен (нужен для сборки autoinstall ISO через xorriso)
3. **OpenSSH Client** установлен (для ssh-keygen и подключения)
4. **PowerShell** запущен **от имени администратора**
5. Знать имя физического сетевого адаптера (Wi-Fi / Ethernet). Проверить: `Get-NetAdapter -Physical`

## Структура файлов

```
reference/
├── New-MinimalVm.ps1                    # Главный скрипт создания VM
├── cloud-init/
│   ├── autoinstall-user-data.yaml       # Шаблон автоустановки Ubuntu
│   └── autoinstall-meta-data.yaml       # Метаданные cloud-init
├── iso/
│   └── iso-builder.Dockerfile           # Docker-образ для пересборки ISO
└── DEPLOY.md                            # Эта инструкция
```

## Пошаговая инструкция

### 1. Запустить создание VM

```powershell
# Открыть PowerShell от имени Администратора
cd "D:\My Projects\Projects Another\self-max-client\reference"

# Указать имя сетевого адаптера (узнать через: Get-NetAdapter -Physical)
.\New-MinimalVm.ps1 -NetAdapterName "Ethernet"
```

### 2. Дождаться завершения

Скрипт выполняет:
1. Генерирует SSH-ключ (сохраняет в `.cache\_ssh\self-max-client\`)
2. Скачивает Ubuntu Server ISO (~2.5 GB, кешируется в `.cache\`)
3. Собирает autoinstall ISO через Docker (xorriso) — встраивает cloud-init конфиг
4. Создаёт Hyper-V VM (1 CPU, 2 GB RAM, 20 GB динамический диск)
5. Создаёт два Hyper-V свитча: `selfmax-external` (LAN) и `selfmax-mgmt` (192.168.251.x)
6. Запускает VM с автоустановкой

**После запуска VM нужно подождать ~10-15 минут** — Ubuntu устанавливается автоматически. VM перезагрузится сама.

### 3. Подключиться по SSH

```powershell
# Через management сеть (всегда доступно, не зависит от DHCP):
ssh -i ".cache\_ssh\self-max-client\id_ed25519" sandbox@192.168.251.2
```

Если не подключается — VM ещё устанавливается. Подождать и попробовать снова.

### 4. Проверить работоспособность

```bash
# На VM:
uname -a          # Ubuntu 24.04
free -m           # ~2GB RAM
df -h /           # 20GB disk
ip addr           # два интерфейса (LAN + mgmt)
sudo ufw status   # 22/tcp allowed
```

## Дополнительные параметры

```powershell
# Другое имя VM, другие ресурсы:
.\New-MinimalVm.ps1 -VmName "my-vm" -NetAdapterName "Wi-Fi" -CpuCount 2 -MemoryGB 4 -OsDiskGB 40

# Использовать локально скачанный ISO:
.\New-MinimalVm.ps1 -NetAdapterName "Ethernet" -UbuntuIsoPath "C:\ISOs\ubuntu-24.04.3-live-server-amd64.iso"

# Пересоздать VM с нуля (удаляет существующую):
.\New-MinimalVm.ps1 -NetAdapterName "Ethernet" -ForceRecreate

# Использовать свой SSH-ключ:
.\New-MinimalVm.ps1 -NetAdapterName "Ethernet" -SshPublicKeyPath "$env:USERPROFILE\.ssh\id_ed25519.pub"
```

## Сеть

```
Windows Host                          Hyper-V VM (self-max-client)
┌──────────────────┐                  ┌──────────────────────────┐
│                  │                  │                          │
│  192.168.251.1 ──┼── selfmax-mgmt ─┼── 192.168.251.2 (static) │
│  (internal sw)   │                  │                          │
│                  │                  │                          │
│  Physical NIC ───┼── selfmax-ext ──┼── DHCP (LAN)             │
│  (Ethernet/WiFi) │                  │                          │
└──────────────────┘                  └──────────────────────────┘
```

- **mgmt** — всегда доступен с хоста, не зависит от роутера/DHCP. Используйте для SSH.
- **LAN** — доступ в интернет и локальную сеть через DHCP.

## Повторный запуск

Если VM уже существует, скрипт просто запустит её (если выключена) и выведет SSH-команду.
Для полного пересоздания используйте `-ForceRecreate`.

## Удаление VM

```powershell
# PowerShell (Admin):
Stop-VM -Name "self-max-client" -TurnOff -Force
Remove-VM -Name "self-max-client" -Force
# Удалить файлы диска:
Remove-Item -Recurse -Force "D:\My Projects\Projects Another\self-max-client\reference\.cache\self-max-client"
```

## Отличия от onec-infra

| | onec-infra | self-max-client |
|---|---|---|
| Mgmt-сеть | 192.168.**250**.x | 192.168.**251**.x |
| CPU | 4 | 1 |
| RAM | 8 GB | 2 GB |
| Диск | 200 GB | 20 GB |
| Docker | Да (в cloud-init) | Нет |
| UFW порты | SSH + 1C + Postgres | Только SSH |
| Docker Compose стек | postgres + onec-server + onec-web | Нет |
| Deploy скрипт | Deploy-OnecInfra.ps1 | Не нужен |
