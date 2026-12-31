# Notas

App de notas pessoal (Flutter) para Android e macOS: editor de blocos, sincronizacao P2P na mesma rede Wi-Fi via mDNS com CRDT, dados locais criptografados e widget de tela inicial no Android.

## Baixar o app Android (APK)

Pelo navegador do **celular** (pode ser com dados moveis, fora da rede do Inter):

- Recomendado (celulares modernos): https://github.com/G10metric/notas-app/releases/download/v1.0/notas-arm64.apk
- Universal (compativel com todos): https://github.com/G10metric/notas-app/releases/download/v1.0/notas-completo.apk

Pagina de releases: https://github.com/G10metric/notas-app/releases/tag/v1.0

Depois de baixar, toque no arquivo `.apk` e permita "instalar apps de fontes desconhecidas" quando o Android pedir.

## Compilar o app de macOS

O binario de macOS precisa ser gerado no proprio Mac (nao da para compilar no Linux). No Terminal:

```bash
# 1. Instale o Flutter, se ainda nao tiver (https://docs.flutter.dev/get-started/install/macos)
# 2. Dentro desta pasta do projeto:
flutter config --enable-macos-desktop
flutter pub get
flutter run -d macos          # roda em modo debug
# ou gere o app release:
flutter build macos
# resultado em: build/macos/Build/Products/Release/notas.app
```

## Compilar o APK do zero (opcional)

```bash
flutter pub get
flutter build apk --release                 # APK universal
flutter build apk --release --split-per-abi  # APKs por arquitetura (menores)
```
