# Первоначальная настройка VPS · плейбук для агента

**Область:** один новый VPS, Ubuntu 22.04/24.04 или Debian 12, systemd, пакетный OpenSSH (`ssh.service`), прямой доступ с машины оператора. Это инструкция по шагам, не команда для пакетного запуска. Сначала прочитай её целиком. Без конкретного адреса и разрешения на изменения — только план.

**Главное правило: пока новая независимая SSH-сессия по указанному ключу не подтвердила административные права, не отключай пароль и не меняй сетевой доступ.** Не принимай `ping`, открытый порт, старую сессию или наличие `authorized_keys` за доказательство входа.

## 0. Входные данные и страховка

Уточни у владельца:

- Адрес, фактический TCP-порт SSH, пользователя (`root` либо администратор с `sudo -n`), путь к локальному ключу и способ сверить **host key** через консоль провайдера.
- Какие ещё администраторы должны сохранить вход. Политика SSH будет общей. Для каждого нужен проверенный ключ, иначе **стоп**.
- Какие входящие `порт/протокол` и источники нужны, включая IPv6, веб, ACME, VPN и мониторинг. Отсутствие списка не означает «только SSH». Отдельно подтверди возможность аварийного доступа через консоль провайдера.

**A — текущая сессия на VPS** (или консоль). Держи её открытой до итоговой проверки. Если агент не может удерживать сессию, её держит оператор. **B — локальный терминал** с OpenSSH и Bash, команды из корня этого репозитория. Не отправляй приватный ключ на VPS, не проси пароль в чат, не сохраняй секреты в репозитории. Никаких перезагрузок, `dist-upgrade`, очистки чужих правил или смены SSH-порта.

В **B** задай параметры. Ниже только пример с зарезервированным адресом, замени все значения:

```bash
HOST=192.0.2.10
PORT=2222
ADMIN='admin'
KEY="$HOME/.ssh/id_ed25519"
guard() { ./scripts/ssh-guard.sh "$1" "$ADMIN" "$HOST" "$PORT" "$KEY"; }
```

В **A** до `sudo -i` запиши `printf '%s\n' "$SSH_CONNECTION"` (клиент, исходный порт, сервер, **порт sshd**). Далее команды A — из Bash от root. Проверь исходное состояние:

```bash
cat /etc/os-release
ss -lntup
systemctl --failed --no-pager
systemctl status ssh.service ssh.socket --no-pager
sshd -t && sshd -T | grep -E '^(port|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|permitrootlogin) '
grep -Ein '^[[:space:]]*(Include|Match|AuthenticationMethods|AllowUsers|DenyUsers)\b' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf
command -v ufw >/dev/null && ufw status verbose
command -v nft >/dev/null && nft list ruleset
command -v iptables-save >/dev/null && iptables-save
command -v ip6tables-save >/dev/null && ip6tables-save
systemctl list-timers --all --no-pager
```

Отсутствие необязательной службы или пакета на новом VPS допустимо. Проверь нестандартные `Include`, `Match`, MFA, второй sshd, нестандартные параметры `ExecStart`, NAT с заменой порта, bastion. Если они есть — **не применяй шаблон автоматически**. Сверь порт с `ss`, не доверяй одному `sshd -T` при socket activation. Запиши исходную доступность нужных сервисов, не публикуя содержимое конфигов и логов.

## 1. Сначала ключ, только потом запрет пароля

1. В консоли провайдера сверь `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` с предъявляемым отпечатком. Зарегистрируй подтверждённый ключ хоста в локальном `known_hosts` для точного адреса и порта. При несовпадении остановись, не отключай проверку.
2. Если ключ не установлен, владелец добавляет **публичную** часть через консоль или из B интерактивно: `ssh-copy-id -i "$KEY.pub" -p "$PORT" "$ADMIN@$HOST"`. Не заменяй существующие ключи. Проверь владельца, права `700` на `.ssh`, `600` на `authorized_keys` и фактический `AuthorizedKeysFile`. Для ключа с passphrase владелец сам делает локальный `ssh-add "$KEY"`.
3. В **B** выполни `guard check`. Для других администраторов повтори с их параметрами на их машинах. **Любая ошибка — стоп до записи**. При отсутствии `sudo -n` не выдавай NOPASSWD ради скрипта. Согласуй другой проверенный административный доступ.
4. После подтверждения всех входов запусти в **B** `guard apply`. Скрипт **повторяет проверку сам**, даже если пропустили шаг 3. Не запускай удалённый фрагмент отдельно. Не продолжай при ненулевом коде.
5. Проверь `guard verify` из B и у других администраторов. В A: `sshd -t`, затем `sshd -T -C user=ИМЯ,host=IP_КЛИЕНТА,addr=IP_КЛИЕНТА,laddr=IP_СЕРВЕРА,lport=ПОРТ` с реальными значениями. Ожидай `pubkeyauthentication yes`, `authenticationmethods publickey`, `passwordauthentication no`, `kbdinteractiveauthentication no`.

**Что делает [ssh-guard.sh](scripts/ssh-guard.sh).** Каждый вход — новое TCP-соединение без SSH-профилей и мультиплексирования (`-F /dev/null -S none`), `BatchMode=yes`, `IdentitiesOnly=yes`, только `publickey`, без пароля и keyboard-interactive. Проверяется не только exit code, но и метод аутентификации OpenSSH, ответ на разовую команду, пользователь, порт и права. После изменения первый список разрешённых сервером методов должен содержать **только** `publickey`. Неверные пароли для теста не отправляются.

Перед записью скрипт копирует конфиги в `/root/vps-ssh.*`, ставит независимый таймер отката на 5 минут, создаёт только новый `00-vps-key-only.conf`, проверяет `sshd -t` и фактические значения `sshd -T` глобально и с `-C`. Это учитывает порядок `Include` и cloud-init. Затем — `reload`, не `restart`. Таймер снимается только после нового успешного входа и проверки методов. Повторная настройка уже подходящей политики не нужна. Скрипт не разблокирует root, не меняет PAM, системные пароли и ключи.

**Сбой SSH:** сохрани A. Посмотри `systemctl list-timers --all 'vps-ssh-rollback-*'`. При обрыве не отменяй таймер: дождись возврата исходной политики или выполни из A/консоли `bash /root/vps-ssh.XXXXXXXX/rollback.sh` по пути **этого** запуска. Проверь `sshd -t` и `guard check`. Не включай пароль вслепую. Не запускай другой этап при ожидающем откате.

## 2. Подготовь пакеты и резервную копию

В **A** задай `SSH_PORT` равным проверенному порту sshd (например, `SSH_PORT=2222`), сохрани его до конца. Проверь `dpkg --audit` и отсутствие активной установки. Не удаляй lock-файлы. Устанавливай только недостающие пакеты. Посмотри симуляцию; при удалениях, неожиданных обновлениях или требовании перезапуска остановись:

```bash
apt-get update
apt-get -s install --no-install-recommends --no-upgrade ufw iptables logrotate
# Только после проверки плана:
NEEDRESTART_MODE=l apt-get install --no-install-recommends --no-upgrade ufw iptables logrotate
BKP=$(mktemp -d /root/vps-baseline.XXXXXXXX)
printf 'Копия: %s\n' "$BKP"
cp -a /etc/ufw "$BKP/ufw"
cp -a /etc/default/ufw "$BKP/ufw.default"
cp -a /etc/logrotate.conf /etc/logrotate.d "$BKP/"
```

Запиши путь. Не продолжай при ошибке. Перед каждой правкой сохраняй также каждый затрагиваемый файл, а для нового отмечай «отсутствовал». Не копируй на машину оператора секреты VPS.

## 3. UFW: сначала разрешения, затем включение

Проверь `ufw status verbose`, `ufw show added`, `/etc/default/ufw`, правила у провайдера и обе версии IP. Нужен `IPV6=yes` при наличии IPv6. Если UFW уже активен, сравни правила с согласованными и при совпадении только проверь доступ. Если есть расхождения, чужие правила, ограничение источников SSH, Docker/K3s, маршрутизация, туннели или NAT — **стоп для отдельного плана**. Не сбрасывай UFW, не меняй FORWARD, не считай публикуемые контейнерами порты автоматически защищёнными.

Следующий блок — **только для изначально неактивного UFW на чистом хосте**, где подтверждён публичный SSH. В A задай массив `PUBLIC` только из согласованных публичных правил, например `PUBLIC=(80/tcp 443/tcp)`. `PUBLIC=()` — лишь при явном выборе «только SSH». Не открывай HTTP, HTTPS, VPN или базы данных по умолчанию. Проверь `ufw --dry-run allow "$SSH_PORT/tcp"`, аналогично каждое правило и `ufw --dry-run enable`.

```bash
(
  set -euo pipefail
  export LC_ALL=C
  : "${BKP:?нет каталога копии}" "${SSH_PORT:?нет порта SSH}"
  [[ -f $BKP/ufw.default && -d $BKP/ufw ]]
  declare -p PUBLIC >/dev/null
  [[ $SSH_PORT =~ ^[1-9][0-9]{0,4}$ && $SSH_PORT -le 65535 ]]
  [[ $(ufw status) == 'Status: inactive' ]]
  for rule in "${PUBLIC[@]}"; do
    [[ $rule =~ ^([1-9][0-9]{0,4})/(tcp|udp)$ && ${BASH_REMATCH[1]} -le 65535 ]]
  done
  cat >"$BKP/rollback-ufw.sh" <<'ROLLBACK'
set -eu
cd "$(dirname "$0")"
ufw --force disable
cp -a ufw/. /etc/ufw/
cp -a ufw.default /etc/default/ufw
ROLLBACK
  timer="vps-ufw-${BKP##*.}"
  echo "Таймер: $timer.timer"
  systemd-run --unit="$timer" --on-active=5min --timer-property=AccuracySec=1s \
    /bin/bash "$BKP/rollback-ufw.sh"
  systemctl is-active --quiet "$timer.timer"
  ufw allow "$SSH_PORT/tcp" comment 'SSH'
  for rule in "${PUBLIC[@]}"; do ufw allow "$rule"; done
  ufw default deny incoming
  ufw default allow outgoing
  ufw --force enable
  ufw status verbose
)
```

**Не снимай таймер сразу.** Из B выполни `guard verify`. Снаружи проверь согласованные сервисы их штатными клиентами, в т. ч. по IPv6 при наличии. В A сверь `ufw status numbered`, `ufw status verbose`, `systemctl is-enabled ufw`, отсутствие неожиданных блокировок. Только после успеха всех проверок в A:

```bash
TIMER="vps-ufw-${BKP##*.}.timer"
systemctl is-active --quiet "$TIMER" && systemctl stop "$TIMER"
ufw status verbose
```

Вновь проверь `guard verify` и `Status: active`. Если служба не включена в автозагрузку, на новом VPS выполни `systemctl enable ufw.service` и проверь `systemctl is-enabled ufw`. Если таймер уже сработал — это **не успех**. При сбое оставь таймер либо вызови в A `bash "$BKP/rollback-ufw.sh"`. Он отключает только что включённый UFW и возвращает исходные файлы. Для ранее активного UFW этот откат запрещён.

## 4. Fail2ban: блокировать только SSH

В A проверь `journalctl -u ssh.service -n 10` и `journalctl _COMM=sshd -n 10`: успешные подключения должны быть видны в журнале. Установи `fail2ban python3-systemd` так же, как в шаге 2 (симуляция, затем установка). Если пакет уже был — сначала запиши состояние службы, активные правила (jail), текущие баны и исключения. Сохрани `cp -a /etc/fail2ban "$BKP/"`. Не правь `jail.conf`, не затирай `ignoreip`, не добавляй произвольные адреса в белый список.

На чистом хосте проверь наличие `/etc/fail2ban/action.d/iptables-multiport.conf` и совместимость с используемым UFW бэкендом. Создай `/etc/fail2ban/jail.d/99-vps-sshd.local`, **заменив `SSH_PORT` проверенным числом**. Если файл есть — сравни, при совпадении пропусти запись, при конфликте остановись.

```ini
[sshd]
enabled = true
backend = systemd
port = SSH_PORT
protocol = tcp
banaction = iptables-multiport
action = %(action_)s
findtime = 10m
maxretry = 3
bantime = 1h
bantime.increment = true
bantime.multipliers = 1 2 4 8 16 24
bantime.maxtime = 1d
```

После трёх ошибок за 10 минут срок бана растёт при повторных нарушениях: 1, 2, 4, 8, 16 часов и далее сутки. Для истории блокировок на 7 дней — `/etc/fail2ban/fail2ban.d/99-vps.local` (создай каталог при необходимости). Это **глобальная** настройка; не сокращай уже согласованный срок у других правил:

```ini
[Definition]
dbpurgeage = 604800
```

Убедись, что БД Fail2ban включена. `backend = systemd` читает journal, `logpath` не нужен. Проверь `fail2ban-client -t` **до** применения. При ошибке восстанови изменённые файлы. На новом VPS включи `systemctl enable fail2ban`, затем `systemctl restart fail2ban` для загрузки параметров БД. На действующем сервере не перезапускай чужие правила: для изменений только jail используй `fail2ban-client reload sshd`; изменение глобальных параметров согласуй отдельно.

```bash
fail2ban-client ping
fail2ban-client status
fail2ban-client status sshd
fail2ban-client get sshd ignoreip
fail2ban-client get sshd maxretry
fail2ban-client get sshd findtime
fail2ban-client get sshd bantime
fail2ban-client get sshd actions
fail2ban-client get dbpurgeage
```

Ожидай `pong`, активный `sshd`, `3`, `600`, `3600`, `604800`. Проверь фактическое правило без подбора пароля. Используй только незанятый тестовый адрес TEST-NET, которого нет среди клиентов, исключений и банов. Никогда не блокируй адрес оператора.

```bash
(
  set -e
  TEST_IP=192.0.2.254
  trap 'fail2ban-client set sshd unbanip "$TEST_IP"' EXIT
  fail2ban-client set sshd banip "$TEST_IP"
  iptables -S INPUT | grep -F 'f2b-sshd'
  iptables -S f2b-sshd | grep -F "$TEST_IP"
)
fail2ban-client status sshd
```

Проверь, что переход в `f2b-sshd` ограничен **TCP и реальным портом SSH**, а тестовый адрес удалён. При IPv6 аналогично проверь `2001:db8::254` и `ip6tables`. После любых перезагрузок UFW повторяй контроль цепочек. В B — `guard verify`. При проблеме сними только свой тестовый бан, верни изменённые файлы из копии, проверь `fail2ban-client -t`, верни исходный статус службы и проверь вход из B.

## 5. Ротация файловых журналов

В A проверь `logrotate -d /etc/logrotate.conf`, `systemctl cat logrotate.timer`, `fail2ban-client get logtarget` и `/etc/logrotate.d/`. Определи, кто пишет в каждый файл и как процесс переоткрывает его. Проверь `stat` для прав, владельца и группы. Логи из journal обслуживаются отдельно (шаг 6).

**Один файл — одно правило.** Дорабатывай существующий блок пакета, не добавляй второй для того же пути или пересекающейся маски. Сохрани `create`, `su`, `prerotate`, `postrotate`, `sharedscripts` и права пакета. Не ставь Nginx на сервер, где его нет. Не добавляй ротацию для файлов, которыми уже управляют Docker, kubelet или само приложение.

- **Fail2ban**, если `logtarget` — файл: `weekly`, `rotate 4`, `maxsize 10M`, `compress`, `delaycompress`, `missingok`, `notifempty`. Сохрани штатный `fail2ban-client flushlogs` после ротации. Если пакетного правила нет, пример для стандартного файла и группы `adm`:

```text
/var/log/fail2ban.log {
    weekly
    rotate 4
    maxsize 10M
    missingok
    notifempty
    compress
    delaycompress
    create 0640 root adm
    postrotate
        if systemctl is-active --quiet fail2ban.service; then
            /usr/bin/fail2ban-client flushlogs >/dev/null
        fi
    endscript
}
```

- **Nginx**, только если установлен: `/var/log/nginx/*.log` — те же параметры с `maxsize 50M`. Оставь штатный `invoke-rc.d nginx rotate` или эквивалентный `USR1` главному процессу. Для второго экземпляра — отдельный непересекающийся путь, `maxsize 10M`, сигнал **его** проверенному master PID / systemd-unit. Не используй общий `killall`, перезапуск или `copytruncate` по умолчанию.
- Проверь все правила `logrotate -d /etc/logrotate.conf` (код 0, нет дублей). Только затем `systemctl enable --now logrotate.timer` и `systemctl list-timers --all logrotate.timer`. Ожидай ежедневную проверку. `maxsize` проверяется при запуске, а не непрерывно. `delaycompress` оставляет последний архив несжатым до следующего цикла.
- Для штатного прогона без принуждения: `systemctl start logrotate.service`, затем `systemctl show -p Result logrotate.service` и `journalctl -u logrotate.service -n 20`. `inactive` у завершившегося oneshot — нормально. Если ротация произошла, проверь запись в новые файлы и отсутствие ошибок. Если нет — не выдавай проверку конфигурации за фактическую ротацию. Не выполняй глобальный `logrotate -f`.

При ошибке верни из `$BKP/logrotate.d/` только затронутые файлы, убери только созданные тобой правила, повтори `logrotate -d`. Не удаляй сами журналы.

## 6. Системный журнал journald

`logrotate` не управляет journal. Сначала `journalctl --disk-usage` и `systemd-analyze cat-config systemd/journald.conf`. Если владелец согласовал лимиты и нет требований хранить дольше, используй `/etc/systemd/journald.conf.d/90-vps-retention.conf` (сохрани прежний файл, если был):

```ini
[Journal]
SystemMaxUse=512M
RuntimeMaxUse=128M
MaxRetentionSec=14day
MaxFileSec=1day
```

Это верхние пределы, не гарантия хранения 14 дней. Снижение лимитов может удалить старые данные; без согласования оставь действующую политику. Не выполняй ручной `vacuum`. Проверь итоговые drop-in’ы, затем только `systemctl restart systemd-journald` (не раздельные stop/start). Проверь `systemctl is-active systemd-journald`, `journalctl -u systemd-journald -n 20`, `journalctl --disk-usage`, поступление записей SSH и `fail2ban-client status sshd`. При ошибках верни только свой drop-in в исходное состояние и повтори проверку службы.

## 7. Приёмка и отчёт владельцу

Из B открой **ещё одно** подключение `guard verify`. В A сверь `sshd -t`, `ufw status verbose`, `fail2ban-client status sshd`, `logrotate -d /etc/logrotate.conf`, `systemctl list-timers --all`, `systemctl --failed`. Проверь, что нет ожидающих таймеров `vps-*-rollback-*` или `vps-ufw-*`, а службы и согласованные внешние сервисы в исходном рабочем состоянии. Только после этого закрой A.

Отчёт: хост и порт, результат отдельного входа **до и после**, разрешённые порты и источники, параметры и тест Fail2ban, ротация и дата следующего таймера, статус journald, пути резервных копий, что пропущено и почему. Не показывай секреты. Не заявляй «всё работает» без проверки. Повторный запуск начинай с инвентаризации: пропускай совпадающие настройки, не накапливай правила, архивы и таймеры.
