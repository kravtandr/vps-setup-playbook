#!/usr/bin/env bash
# Запускается на машине оператора (Bash 3.2+, OpenSSH), НЕ на VPS.
set -euo pipefail
umask 077
export LC_ALL=C

die() { printf 'СТОП: %s\n' "$*" >&2; exit 1; }
usage() { die 'ssh-guard.sh {check|apply|verify} USER HOST PORT IDENTITY'; }
[[ $# == 5 ]] || usage
mode=$1 login=$2 host=$3 port=$4 key=$5
case $mode in check|apply|verify) ;; *) usage ;; esac
[[ $login =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]] || usage
[[ $host =~ ^[A-Za-z0-9:][A-Za-z0-9.:-]*$ ]] || usage
[[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || usage
[[ -f $key && -r $key ]] || die 'Нет указанного локального ключа.'
ssh-keygen -lf "$key" >/dev/null || die 'Не удалось проверить файл ключа.'

# -F отключает все профили, -S none исключает старое ControlMaster-соединение.
client=(ssh -F /dev/null -S none -T -o ControlMaster=no -o ControlPersist=no
  -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no
  -o ForwardAgent=no -o ClearAllForwardings=yes -o ConnectTimeout=12
  -o ServerAliveInterval=10 -o ServerAliveCountMax=2 -o ConnectionAttempts=1
  -o IdentitiesOnly=yes -o CertificateFile=none -o PreferredAuthentications=publickey
  -o PubkeyAuthentication=yes -o PasswordAuthentication=no
  -o KbdInteractiveAuthentication=no -o HostbasedAuthentication=no -o GSSAPIAuthentication=no
  -p "$port" -l "$login" -i "$key")
priv='sudo -n -- '
[[ $login != root ]] || priv=''
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

probe() {
  local requirement=$1 nonce="$RANDOM-$RANDOM-$$" reply methods
  # Код 0 или открытый TCP-порт недостаточны: проверяем метод, пользователя,
  # порт на сервере, исполнение команды и наличие административных прав.
  : >"$work/ssh.log"
  if ! reply=$("${client[@]}" -n -v -E "$work/ssh.log" "$host" \
    "test \"\$(id -un)\" = '$login' && test \"\${SSH_CONNECTION##* }\" = '$port' &&
     test \"\$(${priv}id -u)\" = 0 && printf '%s' '$nonce'"); then
    tail -n 3 "$work/ssh.log" >&2
    die 'Новый вход по ключу, проверка порта или sudo -n не прошли.'
  fi
  [[ $reply == "$nonce" ]] || die 'Нет ожидаемого ответа удалённой команды.'
  grep -Eq 'Authenticated to .* using "publickey"|Authentication succeeded \(publickey\)' "$work/ssh.log" \
    || die 'OpenSSH не подтвердил аутентификацию publickey.'
  methods=$(awk '/Authentications that can continue: / {sub(/\r$/, ""); print $NF; exit}' "$work/ssh.log")
  if [[ $requirement == only && $methods != publickey ]]; then
    die "Ожидался только publickey, получено: ${methods:-не определено}."
  fi
  printf 'OK: новая SSH-сессия %s@%s:%s, ключ и права подтверждены; методы: %s\n' \
    "$login" "$host" "$port" "${methods:-не определены}"
}

case $mode in
  check)  probe key; exit 0 ;;
  verify) probe only; exit 0 ;;
  apply)  probe key ;;  # Обязательная проверка прямо перед первой записью.
esac

unit="vps-ssh-rollback-$(date +%s)-$$-$RANDOM"
printf 'Для нового файла откат через 5 минут. Имя таймера: %s.timer\n' "$unit"
state=$("${client[@]}" "$host" "exec ${priv}bash -s -- '$login' '$unit' \"\$SSH_CONNECTION\"" <<'REMOTE'
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
user=$1 unit=$2
read -r addr _ laddr lport <<<"$3"
ctx="user=$user,host=$addr,addr=$addr,laddr=$laddr,lport=$lport"
file=/etc/ssh/sshd_config.d/00-vps-key-only.conf
[[ $EUID == 0 && -d /etc/ssh/sshd_config.d ]]
systemctl is-active --quiet ssh.service
sshd -t
shopt -s nullglob
if grep -Eiq '^[[:space:]]*Match[[:space:]]' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; then
  echo 'Найден Match: нужен ручной анализ всех контекстов.' >&2; exit 1
fi
if [[ -n $(systemctl list-units --state=active --no-legend 'vps-ssh-rollback-*.timer') ]]; then
  echo 'Уже есть незавершённый откат SSH.' >&2; exit 1
fi
for scope in global client; do
  opts=(); if [[ $scope == client ]]; then opts=(-C "$ctx"); fi
  before=$(sshd -T "${opts[@]}")
  grep -Eq '^authenticationmethods (any|publickey)$' <<<"$before" || {
    echo 'Нестандартная аутентификация или MFA: не меняем.' >&2; exit 1; }
done
validate() {
  local config setting
  config=$(sshd -T "$@") || return 1
  for setting in 'pubkeyauthentication yes' 'passwordauthentication no' \
      'kbdinteractiveauthentication no' 'authenticationmethods publickey'; do
    grep -Fxq "$setting" <<<"$config" || return 1
  done
}
if validate && validate -C "$ctx"; then printf unchanged; exit 0; fi
[[ ! -e $file && ! -L $file ]] || { echo "Не перезаписываю $file" >&2; exit 1; }
backup=$(mktemp -d /root/vps-ssh.XXXXXXXX)
cp -a /etc/ssh/sshd_config /etc/ssh/sshd_config.d "$backup/"
printf 'Копия: %s; ручной откат: bash %s/rollback.sh\n' "$backup" "$backup" >&2
cat >"$backup/policy" <<'POLICY'
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
POLICY
cat >"$backup/rollback.sh" <<'ROLLBACK'
set -eu
rm -f -- /etc/ssh/sshd_config.d/00-vps-key-only.conf
/usr/sbin/sshd -t
systemctl reload ssh.service
ROLLBACK
systemd-run --quiet --unit="$unit" --on-active=5min --timer-property=AccuracySec=1s \
  /bin/bash "$backup/rollback.sh"
systemctl is-active --quiet "$unit.timer"
install -o root -g root -m 0644 "$backup/policy" "$file"
if ! sshd -t || ! validate || ! validate -C "$ctx"; then
  echo 'Настройки не вступят в силу (проверьте порядок Include). Отмена.' >&2
  rm -f -- "$file"
  systemctl stop "$unit.timer"
  exit 1
fi
systemctl reload ssh.service
printf armed
REMOTE
)
[[ $state == armed || $state == unchanged ]] || die 'Неожиданный статус SSH. Проверьте таймер из сессии A.'
probe only
if [[ $state == armed ]]; then
  "${client[@]}" -n "$host" \
    "${priv}systemctl is-active --quiet '$unit.timer' && ${priv}systemctl stop '$unit.timer'" \
    || die 'Не удалось подтвердить отмену отката. Проверьте таймер из сессии A.'
  echo 'Автооткат снят после новой проверки.'
  probe only
else
  echo 'Уже настроено, ничего не изменено.'
fi
