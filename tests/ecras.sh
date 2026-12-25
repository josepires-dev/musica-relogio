#!/bin/bash
# Abre a app nos simuladores com musicas de ensaio e guarda imagens dos ecras.
set -x
mkdir -p ecras
pick() {
  xcrun simctl list devices available -j | python3 -c "
import json,sys
for rt, devs in sorted(json.load(sys.stdin)['devices'].items(), reverse=True):
    if '$1' in rt:
        for d in devs:
            if '$2' in d['name']: print(d['udid']); sys.exit()"
}

phone=$(pick iOS 'iPhone 16')
app=$(find sim/Build/Products -maxdepth 2 -name Musica.app | head -1)
xcrun simctl bootstatus "$phone" -b
xcrun simctl install "$phone" "$app"
docs="$(xcrun simctl get_app_container "$phone" pt.josepires.musica data)/Documents"
mkdir -p "$docs/Festa"
python3 - "$docs" <<'PY'
import math, struct, sys, wave
names = ["Os Navegantes - Mare Alta", "Clara Mendes - Noite em Lisboa", "Os Navegantes - Cafe Frio", "Rui Farol - Linha do Norte",
         "Clara Mendes - Vento Sul", "Rui Farol - Domingo Lento", "Banda do Cais - Segunda Volta", "Banda do Cais - Luz Acesa",
         "Os Navegantes - Ultimo Barco", "Clara Mendes - Rua Direita", "Festa/Rui Farol - Pista Um", "Festa/Banda do Cais - Pista Dois"]
for i, name in enumerate(names):
    with wave.open(f"{sys.argv[1]}/{name}.wav", "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(22050)
        w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(t * (220 + 30 * i) * 6.283 / 22050))) for t in range(22050 * 30)))
PY
shot() {
  xcrun simctl terminate "$phone" pt.josepires.musica
  xcrun simctl launch "$phone" pt.josepires.musica -demo "${@:2}"
  sleep 18
  xcrun simctl io "$phone" screenshot "ecras/$1.png"
}
shot aquecer -tab 0
shot inicio -tab 0
shot pesquisar -tab 1
shot biblioteca -tab 2
shot relogio -tab 3
shot playlist -tab 2 -abrir playlist
shot leitor -tab 0 -abrir leitor
cat "$docs/teste.txt" | tee ecras/teste.txt
ls ~/Library/Logs/DiagnosticReports | tee ecras/crashes.txt
xcrun simctl shutdown "$phone"

watch=$(pick watchOS 'Series')
xcrun simctl bootstatus "$watch" -b
xcrun simctl install "$watch" "$app/Watch/MusicaWatch.app"
xcrun simctl launch "$watch" pt.josepires.musica.watchkitapp -demo
sleep 25
xcrun simctl io "$watch" screenshot ecras/watch.png
exit 0
