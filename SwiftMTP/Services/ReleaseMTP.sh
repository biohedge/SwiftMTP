#!/bin/sh
# Останавливаем службу только при захвате явно обозначенного интерфейса MTP.
# Если служба обслуживает ещё и камеру, оставляем её в покое.
set -eu

conflict() {
    /usr/sbin/ioreg -r -c IOUSBHostInterface -w0 -d2 | /usr/bin/awk '
        /^\+-o / { mtp = ($0 ~ /[[:space:]]MTP@[[:xdigit:]]+  <class IOUSBHostInterface,/) }
        /^  \+-o ptpcamerad  <class AppleUSBHostInterfaceUserClient,/ {
            if (mtp) busy = 1
            else camera = 1
        }
        END { exit !(busy && !camera) }
    '
}

conflict || exit 0
service="gui/$(/usr/bin/id -u)/com.apple.ptpcamerad"
# Регистрация в launchd сохраняется: macOS запустит службу по запросу.
/bin/launchctl kill SIGTERM "$service" || exit 1
/bin/sleep 0.3
if conflict; then
    /bin/launchctl kill SIGKILL "$service" || exit 1
    /bin/sleep 0.3
fi
