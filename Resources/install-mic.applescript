on run arguments
    set appPath to item 1 of arguments
    set sourcePath to appPath & "/Contents/PlugIns/SkyPortMic.driver"
    set targetPath to "/Library/Audio/Plug-Ins/HAL/SkyPortMic.driver"
    set verification to "=anchor apple generic and identifier \"org.skydriveport.microphone\" and certificate leaf[subject.OU] = \"__SKYPORT_SIGNING_TEAM__\""
    set check to "/usr/bin/codesign --verify --strict -R " & quoted form of verification & " "
    set shellCmd to "set -eu; test ! -e " & quoted form of targetPath & "; " & check & quoted form of sourcePath & "; stage=$(/usr/bin/mktemp -d /Library/Audio/Plug-Ins/HAL/.skyport.XXXXXX); /usr/bin/ditto " & quoted form of sourcePath & " \"$stage/SkyPortMic.driver\"; " & check & "\"$stage/SkyPortMic.driver\"; /usr/sbin/chown -R root:wheel \"$stage/SkyPortMic.driver\"; /bin/chmod -R go-w \"$stage/SkyPortMic.driver\"; /bin/mv \"$stage/SkyPortMic.driver\" " & quoted form of targetPath & "; /bin/rmdir \"$stage\"; /usr/bin/killall coreaudiod"
    do shell script shellCmd with administrator privileges with prompt "SkyPort установит подписанный виртуальный микрофон и перезапустит звук Mac."
end run
