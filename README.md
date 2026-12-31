# Notas — notas pessoais para macOS e Android, sem nuvem

App de notas com editor em blocos (estilo Notion), formatação rica, listas de
tarefas, tabelas, mídia, pastas, histórico de versões, widget para Android e
sincronização **direta** entre Mac e celular na mesma rede Wi-Fi. Nenhum dado
sai dos seus aparelhos.

## Por que Flutter

Uma única base de código em Dart gera o app desktop do macOS e o APK do Android,
com renderização própria (o editor é igual nas duas plataformas). Ele tem
plugins maduros para tudo de que o app precisa: SQLCipher, Keychain/Keystore,
mDNS/Bonjour, câmera para ler QR e player de vídeo. As partes que não dá para
fazer em Flutter, como o widget de tela inicial do Android, foram escritas em
Kotlin e conversam com o Dart por um canal de plataforma.

## Estrutura

```
lib/
  core/         CRDT (HLC, log de operações, árvore de blocos, índices fracionários)
  data/         Repositório, SQLCipher, segredos no Keychain/Keystore
  media/        Mídia cifrada em blocos AES-GCM + servidor local p/ o player de vídeo
  sync/         Identidade Ed25519, canal cifrado com autenticação mútua, sessão, mDNS
  ui/           Telas, temas, editor em blocos (texto rico, tabelas, mídia, arrastar)
  widget/       Ponte com o widget Android, edição rápida e configuração do widget
android/app/src/main/kotlin/…  Widget (RemoteViews), cifra com Android Keystore
test/           Testes de CRDT, sincronização real via TCP, blocos e interface
```

## Requisitos no Mac

1. **Xcode** (App Store), depois abra-o uma vez e rode `sudo xcodebuild -runFirstLaunch`.
2. **CocoaPods**: `brew install cocoapods`.
3. **Flutter 3.27** (stable):
   ```bash
   brew install --cask flutter      # ou baixe de https://docs.flutter.dev/get-started/install/macos
   flutter --version                # deve mostrar 3.27.x
   flutter doctor
   ```
4. Para gerar o APK no Mac: **Android Studio** (instala o Android SDK) e um JDK 17
   (`brew install --cask temurin@17`), e depois `flutter doctor --android-licenses`.

## Rodar / gerar o app do macOS

```bash
cd notas
flutter pub get
flutter run -d macos            # modo desenvolvimento
# ou build de release:
flutter build macos --release
open build/macos/Build/Products/Release/notas.app
# opcional: copiar para Aplicativos
cp -R build/macos/Build/Products/Release/notas.app /Applications/Notas.app
```

O build usa a assinatura local ("Sign to Run Locally"). Se o macOS bloquear na
primeira abertura, clique com o botão direito no app e escolha **Abrir**. Na
primeira vez o macOS também pergunta se o app pode acessar a **rede local**:
responda **Permitir**, porque a sincronização depende disso.

Se a chave do Keychain der erro de assinatura (`errSecMissingEntitlement`), abra
`macos/Runner.xcworkspace` no Xcode, vá em *Runner → Signing & Capabilities*,
escolha seu Apple ID pessoal (gratuito) como *Team* e compile de novo.

## Gerar e instalar o APK no Android

```bash
cd notas
flutter pub get
flutter build apk --release
# APK gerado em: build/app/outputs/flutter-apk/app-release.apk
```

Instalação:
- **Por cabo (adb):** ative *Opções do desenvolvedor → Depuração USB* e rode
  `adb install -r build/app/outputs/flutter-apk/app-release.apk`.
- **Sem cabo:** copie o `.apk` para o celular (AirDrop para Android não existe;
  use Google Drive pessoal, cabo, ou `python3 -m http.server` no Mac e abra no
  navegador do celular), toque no arquivo e permita "instalar apps desconhecidos"
  para o app que abriu o arquivo.

O APK de release vem assinado com a chave de debug da máquina que o gerou
(`~/.android/debug.keystore`). Para instalar atualizações por cima sem perder
dados, gere sempre na mesma máquina, ou crie sua própria keystore
([guia](https://docs.flutter.dev/deployment/android#signing-the-app)).

## Parear os aparelhos (uma única vez)

1. Conecte o Mac e o celular **na mesma rede Wi-Fi**.
2. Abra o app nos dois.
3. No **Mac**: clique no ícone de engrenagem (Ajustes, ou ⌘,) → **Mostrar QR de pareamento**.
4. No **Android**: Pastas → toque no indicador de sincronização (canto superior
   direito) ou abra Ajustes → **Ler QR do Mac**, permita o uso da câmera e aponte para o QR.
5. Os dois mostram "Pareado" e fazem a primeira sincronização na hora.

Depois disso tudo é automático: os aparelhos se encontram via Bonjour/mDNS
sempre que estiverem na mesma rede, sincronizam ao abrir o app, a cada 30 s e
2 s depois de cada edição. O indicador (barra lateral no Mac, topo no Android)
mostra o status e a hora da última sincronização. Em Ajustes dá para
sincronizar manualmente ou remover um pareamento.

O QR vale por 5 minutos e só pode ser usado uma vez. Ele contém o endereço do
Mac, a chave pública do Mac e um segredo aleatório de 256 bits.

## Segurança

| Item | Como funciona |
|---|---|
| Banco de dados | SQLCipher (AES-256), `PRAGMA temp_store=MEMORY` |
| Chave do banco | 256 bits aleatórios no **Keychain** (macOS) / **EncryptedSharedPreferences** com chave mestra no **Android Keystore** |
| Mídias | Arquivos `.enc` em blocos de 64 KiB, AES-256-GCM, AAD = id+índice; o player de vídeo recebe os dados decifrados em memória de um servidor HTTP em `127.0.0.1` com token aleatório. Nada é gravado aberto em disco |
| Widget | Conteúdo cifrado com chave AES-256-GCM **não exportável** do Android Keystore (`noBackupFilesDir`) |
| Backup do Android | Desligado (`allowBackup=false` e regras de extração vazias) |
| Identidade | Par de chaves Ed25519 por aparelho, guardado no Keychain/Keystore |
| Canal de sync | Handshake com X25519 efêmero e assinaturas Ed25519 sobre a transcrição (no estilo do Noise XX), chaves de sessão via HKDF-SHA256, mensagens AES-256-GCM com nonce por contador. Autenticação **mútua**: cada lado só aceita chaves públicas pareadas. No pareamento, o celular prova que conhece o segredo do QR (HMAC) e confere a chave pública do Mac que veio no QR |
| Logs | O app não registra conteúdo de notas |

## Sincronização e conflitos (CRDT)

Cada alteração vira uma operação `(entidade, campo, valor)` com um relógio
lógico híbrido (HLC). O estado é uma função determinística do conjunto de
operações, então os dois aparelhos convergem para o mesmo resultado
independentemente da ordem em que as alterações chegam.

- Campos simples (marcado, cor, pasta…): vence a última escrita (LWW por campo).
- Estrutura (mover blocos): LWW em `parent`/`order` com índices fracionários;
  movimentos concorrentes que criariam ciclo são descartados de forma determinística.
- **Texto e tabelas editados nos dois aparelhos ao mesmo tempo:** a versão mais
  recente fica no bloco e a outra é preservada num bloco logo abaixo (marcado
  como conflito). Nada se perde.
- A troca é incremental: vetores de versão garantem que só as operações e as
  mídias que faltam são enviadas.

## Atalhos (Mac)

| Atalho | Ação |
|---|---|
| ⌘N / ⇧⌘N | Nova nota / nova pasta |
| ⌘F | Buscar |
| ⌘, | Ajustes |
| ⌘B ⌘I ⌘U ⇧⌘X | Negrito, itálico, sublinhado, tachado |
| Tab / ⇧Tab | Avançar / recuar recuo (sublista) |
| ⌘↩ | Marcar/desmarcar to-do |
| / | Menu de blocos |
| ↑ ↓ | Navegar entre blocos |

No Android, segure a alça ⋮⋮ para arrastar blocos e use a barra de formatação
para recuar e avançar.

## Widget do Android

Segure na tela inicial → Widgets → **Notas**. Ao adicionar, escolha a nota, a
cor do texto, a cor do fundo e a opacidade (0–100%). Você pode ter vários
widgets, cada um com sua configuração (segure o widget → reconfigurar). Toque
na caixinha para marcar ou desmarcar um to-do (o item vai para o fim, tachado).
Toque no texto ou no título para abrir a janela de edição rápida.

## Testes

```bash
flutter test
```

- `test/crdt_test.dart`: convergência com 3 réplicas em ordem aleatória, edições
  simultâneas no mesmo bloco sem perda, ciclos e envio incremental.
- `test/sync_test.dart`: pareamento real por TCP com canal cifrado, segredo
  errado, aparelho não pareado, edições simultâneas offline nos dois aparelhos
  e mídia incremental (e que o arquivo em disco não tem o conteúdo aberto).
- `test/blocks_test.dart`: aninhamento sem restrições, arrastar (antes, depois,
  dentro, fora, com filhos), Tab/Shift+Tab, reordenação de to-dos, busca em
  toggles fechados e tabelas, fixadas e histórico.
- `test/editor_widget_test.dart`: interface do editor (marcar to-do, arrastar
  pela alça com o mouse, Tab, Shift+Tab e Enter).
