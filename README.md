# Vistazo

Screenshots for macOS in the style of KDE's Spectacle: select an area, draw on it right there, and
copy it, save it or **ask GPT, Claude or Gemini about it** without leaving the capture.

![The editor over a capture, with the question box open](docs/editor.png)

[En español](#en-español) · [Windows and Linux](#windows-and-linux)

## What it does

- **⇧⌘1 opens a new, empty chat window** every time, even if another one is already empty.
- **⇧⌘2 freezes the screen.** Drag an area, click a window, or press ⌘A for the whole screen.
- **Draw on top:** pen, highlighter, line, arrow, rectangle, ellipse, pixelate, blur, text and
  numbered marks. Everything can be moved, restyled, deleted and undone.
- **Copy a color:** the eyedropper shows the color under the pointer, and a click copies it as `#RRGGBB`. It reads the
  original capture, without your drawings, and gives the sRGB value that a web page uses, also on Display P3 screens.
- **Accept, Save, Save As, Copy, Extract Text** (on-device OCR, with [three to choose from](#extract-text)),
  **Share** or open in Preview.
- **Ask AI:** pick a model, write a question and press Return. The capture is attached with your
  drawings, and the answer arrives in a floating window where you can keep asking. While the box is
  open, every capture starts with the cursor in it.
- **Hide sensitive text:** click the shield in the drawing tools to scan the selection on this
  Mac. You can also use it when editing a picture before sending it. Check the black boxes before
  sharing. Move or delete individual boxes with the move tool, or undo the whole scan with ⌘Z.
- **Private conversation:** use the eye in Ask AI before sending the capture, or click the eye next to
  the globe in a chat. The window gets a generic title and its menu preview is hidden.
- **Quick Questions:** use the speech bubble inside the question field to insert a template at the end of your
  draft. Edit it before sending. Add, change or remove templates in Settings → Quick Questions.
  Templates are saved in preferences independently of chat history.
- **Pin a capture:** choose Export → Pin Capture or press ⌘P to float the annotated image above
  other windows. Drag the title bar, resize the window, adjust opacity or copy the annotated image
  at full resolution.
- **Capture Last Area:** choose it in the menu bar, or press ⌘R in the editor. This selects the
  previous area on a fresh capture. Only its coordinates and display information are kept, until
  you quit. Full-screen captures and cancelled selections leave the last area unchanged.
- **Delayed capture:** the menu bar icon can wait 3, 5 or 10 seconds, to capture an open menu. Choose how long in
  Settings → General.
- **More images in the same conversation:** take another capture from the answer window, choose
  files, paste them or drag them there. Up to 10 images per conversation. Click one to see it in
  large and, before sending it, to crop it or draw on it.
- **Menu bar icon:** take a capture, capture and ask right away, start a conversation with only text,
  or go on with one of your latest ones.
- **Providers:** OpenAI, Anthropic, Google, DeepSeek and OpenCode Go with your own API key, or your
  **ChatGPT plan** by signing in. You choose which of their models
  appear in the menu.
- **Answers with their format:** tables, nested lists, code to copy and LaTeX formulas, from any model.
- **Copy with format:** copy a table or a whole answer and paste it in Google Docs, Word or a
  spreadsheet with its rows and columns. In a text box it is pasted as text.
- **Several conversations:** in the bar of each window, the eraser (⌘K) starts another one there, and
  the plus (⌘N) opens another window. Previously saved messages stay in the history.
  Use the menu bar icon to switch between open windows or close them. Private chats show an eye
  with a slash in place of a thumbnail.
- **Reasoning at your pace:** in the model menu, the arrow of each model leads to its levels, from
  off to maximum. They start at medium, or at low when there is no medium. More reasoning takes longer
  and costs more. On your Mac it starts switched off in the small models.
- **Web search:** press the globe and it can look things up, with links to its
  sources. See [Web search](#web-search).
- **Models on your Mac:** small vision models, with MLX or llama.cpp. Download them from the model
  menu. They load on demand and release memory when done. With web search enabled, Brave receives
  your question. The image stays on your Mac.
- **History:** saved conversations by day, with their captures. Search it, continue a conversation,
  delete it, or have it cleaned up after some days: by default it is kept until you delete it, and the bottom of the
  History window has both how long to keep it and **Delete All**.
- **Translate a capture (macOS 26):** ⌘T puts the translation in the place of the original text, and
  ⌘T again shows the original. It is read and translated on the Mac, and what you covered is not read.
  A longer translation uses the free space around it. If there is none, it ends in “…”, and Extract Text copies all of it.
  Choose the language and download others in Settings → Translation.

| Conversation | History |
| --- | --- |
| ![Chat](docs/chat.png) | ![History](docs/history.png) |

## Requirements

macOS 15 Sequoia, 26 Tahoe or 27. It uses Liquid Glass on macOS 26 and later. The interface is in
English and Spanish.

## Install

There is no signed download yet, so build it with Xcode 27. With Xcode 26, use `scripts/build-app.sh --no-local`:

```sh
git clone https://github.com/Francisco-cor/vistazo.git
cd vistazo
scripts/build-app.sh
scripts/install.sh   # closes Vistazo, copies it to /Applications and opens it
```

The first time, Vistazo opens its settings: **allow screen recording**, then reopen the app. You can
choose another shortcut there. macOS keeps ⇧⌘3 to ⇧⌘6 for its own captures, and its shortcuts win
over those of any app. If macOS or your custom capture shortcut uses ⇧⌘1,
Vistazo leaves that combination alone and shows it as unavailable in General settings, which also say when macOS
does not accept the capture shortcut. macOS does not tell when another app has the same one: both receive it.

The first build takes several minutes because of MLX. `scripts/build-app.sh --no-local` skips it, and
the app then runs only the GGUF models on the Mac.

Without a signing certificate the app is signed ad hoc, and macOS asks for the permission again
after every rebuild.

## Providers

| Provider | Connects with | Models |
| --- | --- | --- |
| OpenAI | API key | GPT-6.3 Astra, 6.2 Sol, 6.1 Terra and 6 Luna |
| Anthropic | API key | From Claude 5 on. Opus 5.6, Fable 5.2, Sonnet 5.6 and Haiku 5.5 are switched on |
| Google | API key | Gemini 4 Carbon, Neon and Hydrogen, and Gemini Helium |
| ChatGPT plan | *Continue with ChatGPT* in the browser | The same four as OpenAI. Uses the allowance or credits of your plan |
| DeepSeek | API key | DeepSeek V4.1 Flash, the only one that accepts images |
| OpenCode Go | API key | The 29 paid ones [of Go](https://opencode.ai/go) that see images, eight of them switched on |
| On this Mac | A download from the model menu or Settings. Needs Apple silicon | LFM3-VL 2B, Ternary Bonsai 2 2B and 4B, Ministral 3 3B |

The ChatGPT sign-in follows OpenAI's [program for open-source apps](https://developers.openai.com/siwc/token-sharing-open-source).
You can review or limit what Vistazo uses in [ChatGPT › Usage](https://chatgpt.com/settings/usage).

OpenCode says Go is [meant for coding agents](https://opencode.ai/docs/go) and watches for other kinds
of traffic, so check that this use suits your plan.

### Models on the Mac

Measured on an M1 with 8 GB, loading the model for every question:

| Model | Download | First word, small capture | First word, whole screen | Speed | Memory at its peak |
| --- | --- | --- | --- | --- | --- |
| LFM3-VL 2B | 1.6 GB | 2.5 s | 5.8 s | 45 tokens/s | 2.5 GB |
| Ternary Bonsai 2 2B | 1.2 GB | 2.5 s | 6.1 s | 73 tokens/s | 2.2 GB |
| Ternary Bonsai 2 4B | 1.9 GB | 4.3 s | 9.5 s | 35 tokens/s | 2.9 GB |
| Ministral 3 3B (GGUF) | 2.6 GB | 6.3 s | 9.3 s | 23 tokens/s | 3.5 GB |

The first question after a while is slower, from 8 to 23 seconds here, until macOS has the file in
memory. All of them read text well. Ministral gave the best explanation of a compiler error, then
Bonsai 4B; Bonsai 2B got a simple count wrong. LFM3-VL has
[its own license](https://huggingface.co/LiquidAI/LFM3-VL-2B); the others use Apache 2.0.

Under **Get more** there are bigger ones, all of them with Apache 2.0:

| Model | Download | For Macs with | How it was tested |
| --- | --- | --- | --- |
| Ternary Bonsai 2 9B (GGUF) | 3.2 GB | 16 GB; tight with 8 | On the M1: 17 to 19 s to the first word, 15 tokens/s, 4 GB |
| Qwen3.5 4B | 3.1 GB | 16 GB; tight with 8 | On the M1: 36 to 47 s to the first word, 3.8 GB |
| Gemma 4 E4B (GGUF) | 5.2 GB | 16 GB | Without the GPU |
| Ministral 3 8B (GGUF) | 5.7 GB | 16 GB | Without the GPU, one small picture |
| Qwen3.5 9B (GGUF) | 6.6 GB | 16 GB | Without the GPU, one small picture |

All of them read the text of the picture. The last three do not fit in what the GPU of that M1 can use,
so their speed on a Mac with 16 GB has not been measured.

These have not been run yet, and the list says so. Their files name an architecture and a vision part
that this version of llama.cpp supports:

| Model | Download | Memory, estimated | For Macs with |
| --- | --- | --- | --- |
| Gemma 4 12B (GGUF) | 7.2 GB | 8.7 GB | 16 GB |
| Ternary Bonsai 2.5 27B (GGUF) | 8.3 GB | 9.4 GB | 24 GB; tight with 16 |
| Ministral 3 14B (GGUF) | 9.1 GB | 10.3 GB | 24 GB; tight with 16 |
| Gemma 4 26B A4B (GGUF) | 15.6 GB | 17.2 GB | 32 GB |
| Inkling 2 Mini (GGUF) | 17.3 GB | 18.8 GB | 32 GB |
| Qwen3.8 27B (GGUF) | 17.5 GB | 18.9 GB | 32 GB |
| Gemma 4 31B (GGUF) | 18.9 GB | 21.4 GB | 36 GB |
| Qwen4 35B A3B (GGUF) | 36.1 GB, of which 11.5 stay on the disk | 26.1 GB | 48 GB; tight with 36 |

If you try one, please [say how it went](https://github.com/Francisco-cor/vistazo/issues).

Before a download, the list says whether the model fits in your Mac. It compares two numbers:

- **What the model needs**, an estimate: its files plus a tenth, and 1 GB for the conversation and the
  buffers, or more if the file says so. That is up to 15% over the peaks measured above, and close to what
  llama.cpp plans for the files that have not been run. Reasoning and added pictures need more.
- **What the GPU can use**, which Metal tells for each Mac: 5.3 of the 8 GB of that M1. The tables assume
  two thirds of the memory, or three quarters from 36 GB on, as with macOS 15. Later versions can allow more.

A model fits if it leaves the GPU 1.4 GB free and takes at most three fifths of the memory. Over that it
is tight: close other apps. Over the limit of the GPU, the GGUF ones run on the processor, very slowly,
and one that needs more than all the memory cannot be downloaded.

In a long conversation, the oldest messages are left out when they no longer fit, and the answer says so.

If the connection is cut or you quit, the download can be resumed from Settings for a week. Cancelling it deletes what there was.

llama.cpp is not part of the app: Vistazo downloads it from its official releases (17 MB) with the first
GGUF model, checks its SHA-256, and deletes it with the last one.

New models arrive with new versions of Vistazo. To add one, write its entry in
[`LocalCatalog.swift`](Sources/Vistazo/AI/LocalCatalog.swift), download it and check that it reads a
capture:

```sh
VISTAZO_LOCAL_HELPER=$PWD/build/Vistazo.app/Contents/Helpers/vistazo-mlx.app/Contents/MacOS/vistazo-mlx \
VISTAZO_LOCAL_MODELS="$HOME/Library/Application Support/Vistazo/Models" \
swift test --filter realModels
```

## Keys

| Key | Action |
| --- | --- |
| ⇧⌘1 | Open a new chat window from any app, if the shortcut is available |
| ⇧⌘2 | Start a capture from any app (customizable in Settings → General) |
| ⌘N · ⌘K | In a chat, open another window or start over in the current window |
| Return, double click | Accept (copy, save or both: you choose in Settings) |
| ⌘↩ | Ask AI |
| ⌘P | Pin the selected area in a floating window |
| ⌘R | Select the last area on its original display |
| ⌘C · ⌘S · ⇧⌘S | Copy · Save · Save As |
| ⌘Z · ⇧⌘Z · Delete | Undo · Redo · Delete the selected drawing |
| Tab · ⇧Tab | Choose a window, then the next or the previous one |
| Arrows (with ⇧, 10 points) | Start an area without the mouse; move it or the selected drawing. Hold them to go faster |
| ⌥ and arrows (with ⇧, 10 points) | Change the size of the area. Hold them to go faster |
| ⌘ and arrows (with ⌥, its size) | Take the area to the edge of the screen |
| ⌘T | Translate the text of the area, or show the original again (macOS 26) |
| C · V | Adjust the area · Select and move |
| P · H · L · A · R · E | Pen · Highlighter · Line · Arrow · Rectangle · Ellipse |
| X · B · T · N · I | Pixelate · Blur · Text · Number · Copy a color |
| ⇧ while dragging | Square, circle, or a line at 45° |
| Esc | Close the question, then cancel |

The letters work once there is an area, also with keyboards of other alphabets. While the question box is open, or in a
text that you are writing, they are only letters.

## Web search

It is off until you press the globe, and then stays on. The model decides when to search.

| Model from | Who searches | Price of the search on 27 December 2026 |
| --- | --- | --- |
| Anthropic, OpenAI | The provider | $10 per 1,000 |
| Google | The provider | 5,000 a month included in paid accounts, then $14 per 1,000 |
| DeepSeek | The provider | Included |
| ChatGPT plan | The provider, if your account allows it | See your plan |
| OpenCode Go, and the models on this Mac | Vistazo, with your [Brave Search](https://brave.com/search/api/) key | $5 a month free, then $5 per 1,000 |

The pages found also count as tokens. A model on this Mac does not decide: with the globe on, every
question is searched as you wrote it, so your words go to Brave. The capture does not.

## Extract Text

All three readers run on your Mac. Choose one in Settings → Models. If you copy something else
while text recognition is running, Vistazo leaves the clipboard alone. Click the notification
to copy the recognized text.

| | Download | Whole screen on an M1 | Good at |
| --- | --- | --- | --- |
| Apple Vision | none, it comes with macOS | 0.2 s | Most text. It is the default |
| [PP-OCRv6](https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_onnx) small | 31 MB, and 33 MB for its engine | 3 s | Code, symbols, and tables, which paste in a spreadsheet. It has no “¡” |
| [MiniCPM-OCR 1.0](https://huggingface.co/openbmb/MiniCPM-OCR-1.0-gguf) | 1.7 GB, and llama.cpp | 46 s | Code and difficult captures. It knows Chinese and English best |

With seven lines of code, Vision read two without a mistake, PP-OCRv6 all seven, and MiniCPM-OCR six.

PP-OCRv6 runs in a program of its own, without access to the network, with Microsoft's
[ONNX Runtime](https://github.com/microsoft/onnxruntime) 1.28.3: the official builds from 1.29 on
send usage data from macOS, so do not update it without checking that. To try all three:

```sh
VISTAZO_READER=$PWD/build/Vistazo.app/Contents/Helpers/vistazo-ocr VISTAZO_READER_FOLDER=/some/folder \
swift test --filter realReaders
```

## Privacy

- A capture leaves your Mac only when you press Send, and goes straight to the provider you chose.
  With a model on the Mac it does not leave at all.
  There is no server of ours and no telemetry.
- With the web search on, what is searched goes to your provider or to Brave. The model chooses the words,
  and they may come from the capture; with a model on this Mac, they are the ones you wrote.
- API keys and the ChatGPT session are kept in the macOS keychain.
- The history is stored unencrypted in `~/Library/Application Support/Vistazo/History`. You can turn
  it off. Sending a message while history is off keeps the rest of that chat out of the history,
  even after you turn it back on. Previously saved messages remain. Start a new chat to save again.
- OpenAI and ChatGPT requests are sent with `store: false`. Claude requests to recent models use Anthropic's
  `fallbacks` option: if a safety filter declines a question, another Claude model may answer it.
- Private mode affects Vistazo’s local history. Earlier saved turns remain on disk. Once a private
  turn is added, the rest of the conversation stays out of history. Start another chat to save again.
  The same provider and web search rules apply. Private mode does not hide your active window or
  files you export, and does not prevent temporary processing files.
- By default private conversations are never saved. Settings → History can keep them **locked** instead: each is
  encrypted (P-256, HKDF, AES-256-GCM) for a key of the Secure Enclave, and the History window opens them with
  Touch ID or your password. They lock again after 5 minutes, when you close that window, or when the screen
  locks. Vistazo then lets go of what it had drawn of them, but no app like this can promise that nothing is left in
  memory. A floating chat that is already open stays open until you close it. How many there are, their size and their dates are visible in the folder. Nothing but this Mac can open
  them, so a backup restored on another one cannot either.
- The shield runs Apple Vision locally on request. It looks for likely email addresses, phone and
  account numbers, and some labeled passwords and API keys. It covers entire matching lines with
  opaque boxes. OCR can miss or misread text, and unrelated numbers may match. Review every image,
  especially after changing the crop. Add filled rectangles manually where needed.
- Drawings and black boxes are separate objects only while the editor is open. What you copy, save,
  share or send is a new flat image: the pixels under a black box are not in it, and the box cannot be
  removed. The original capture is not saved.
- Exported images carry no date, device, place or author. They contain the pixels, their size and
  density, and a standard color space (sRGB or Display P3) instead of the profile of your display, which
  names its model. The file name includes the date and time.
- Share and Open in Preview need a file, which stays in your temporary folder. Vistazo deletes those older than
  a day when it opens, and once a day.
- Blur and pixelation always go below the other drawings, so they cannot uncover what a box hides.
- Blurred or pixelated text can sometimes be reconstructed. To hide a password or an account number,
  cover it with a filled rectangle.

## Development

```sh
swift test
VISTAZO_BENCHMARK=1 swift test --filter PerformanceTests    # synthetic history, image reuse and menu
swift run Vistazo --demo picture.png                       # the editor over a picture, no permission needed
VISTAZO_SNAPSHOTS=/some/folder swift test --filter snapshots  # pictures of every window
```

`scripts/release.sh` signs and notarizes a version for other Macs, and writes its Homebrew cask. It needs a
Developer ID certificate.

### How a capture is made

- Vistazo uses ScreenCaptureKit (`SCScreenshotManager`), because macOS 15 no longer offers
  `CGWindowListCreateImage` and `CGDisplayCreateImage` to new builds. Core Graphics is still used for the list of window frames.
- Every display is captured on its own, at its own density (`pointPixelScale`), before the editor
  covers it. There is one editor per display, so an area belongs to one display and never mixes
  Retina and non-Retina pixels.
- Areas are kept in points from the top left corner of their display, and are rounded to whole pixels only
  when exporting.
- Clicking a window selects its frame, without its shadow. It is a crop of the screen, so rounded
  corners show what is behind, and so does anything on top of the window.
- To check it with your displays, from a terminal allowed to record the screen:
  `VISTAZO_DISPLAYS=1 swift test --filter DisplayTests`. It shows a small square on each one and
  compares its edges, pixel by pixel.

## Windows and Linux

There is an early prototype in [`desktop/`](desktop/README.md), written with Qt 6. It is not ready for daily use, and there
is nothing to download yet: you have to build it.

| | macOS | Windows and Linux |
| --- | --- | --- |
| Global shortcut, frozen screen, choosing an area | Yes | Yes |
| Drawing | All the tools | Pen, arrow and rectangle |
| Copy, and pin on top of other windows | Yes | Yes |
| Asking a model, reading text, translating, history | Yes | Not yet |

It has been tried on Windows 11, KDE Plasma and GNOME. Its README says exactly how, and what is known to fail.

Both live in this repository, and neither uses the code of the other:

| Folder | What it has |
| --- | --- |
| `Sources/`, `Tests/`, `Resources/`, `scripts/` | The app for macOS |
| `Local/` | Its helper that runs models on the Mac |
| `desktop/` | The prototype for Windows and Linux |

## En español

Capturas de pantalla para macOS al estilo de Spectacle, de KDE: eliges un área, dibujas encima ahí
mismo y la copias, la guardas o **le preguntas a GPT, Claude o Gemini sobre ella** sin salir de la
captura. Funciona con tus claves de API (también de DeepSeek y OpenCode Go) con tu plan de ChatGPT
o con modelos pequeños en el propio Mac, y guarda un historial de preguntas por día. La interfaz sale
en español si tu Mac está en español.

Si envías un mensaje con el historial desactivado, el resto de ese chat se queda sin guardar incluso
si vuelves a activarlo. Se conserva lo guardado antes. Para volver a guardar, inicia otro chat.

Para instalarla, sigue los comandos de [Install](#install). La primera vez hay que permitir la
grabación de pantalla. El atajo de captura es ⇧⌘2 y se puede cambiar en los ajustes.
Si está disponible, ⇧⌘1 abre una conversación vacía en una ventana nueva cada vez que lo pulsas.
Puedes comprobar su disponibilidad en Ajustes → General.

- El **escudo** del editor usa Vision en el Mac para buscar correos, teléfonos, números de cuenta
  y algunas credenciales. Cubre las líneas detectadas con recuadros negros. Revisa la captura
  antes de compartirla porque puede haber errores u omisiones. Deshaz el análisis con ⌘Z.
- Activa **Conversación privada** con el ojo junto al globo del chat o en el editor de capturas.
  A partir del primer mensaje privado, el resto del chat queda fuera del historial local. Lo ya
  guardado se conserva. El proveedor seleccionado sigue recibiendo el contenido que envíes.
- En **Ajustes → Preguntas rápidas** puedes personalizar las plantillas. El globo de diálogo del
  campo de texto añade la pregunta al borrador para que puedas revisarla antes de enviarla.
  Las plantillas se guardan en los ajustes aunque desactives el historial.
- Si copias algo mientras Vistazo extrae texto, el portapapeles conserva lo último que copiaste.
  Haz clic en el aviso para copiar el texto reconocido.
- **⌘P** fija la captura con sus anotaciones en una ventana flotante. Puedes moverla, cambiar su
  tamaño, ajustar la opacidad y copiar la imagen a resolución completa.
- Cada herramienta tiene su **tecla**: C ajustar el área, V seleccionar y mover, P lápiz, H marcador, L línea, A flecha,
  R rectángulo, E elipse, X pixelar, B desenfocar, T texto, N número e I copiar un color. Con la pregunta abierta, las letras van a ella.
- El **cuentagotas** muestra el color bajo el puntero y lo copia con un clic como `#RRGGBB`, en sRGB y sin tus dibujos.
- La **captura con retraso** del menú espera 3, 5 o 10 segundos. Se elige en Ajustes → General.
- **⌘R** recupera la última área en el editor. También puedes elegir **Capturar última área** en
  el menú de Vistazo. Se usa una captura nueva de la misma pantalla. El encuadre se olvida al salir.

### Windows y Linux

Hay un prototipo inicial en [`desktop/`](desktop/README.md), hecho con Qt 6. Captura, selecciona, dibuja (lápiz, flecha y
rectángulo), copia y fija encima de otras ventanas. Todavía no tiene preguntas a modelos, lectura de texto, traducción ni
historial, y hay que compilarlo.

## License

[MIT](LICENSE). Vistazo is not affiliated with KDE, OpenAI, Anthropic, Google, DeepSeek or OpenCode.
`Sources/SwiftMath` is a copy of [SwiftMath](https://github.com/mgriebling/SwiftMath), with [its MIT license](Sources/SwiftMath/LICENSE),
and uses the Latin Modern Math font, under the [GUST Font License](https://www.gust.org.pl/projects/e-foundry/licenses).
The headers in `Sources/COnnx/onnxruntime` are from Microsoft, with [their own MIT license](Sources/COnnx/onnxruntime/LICENSE).
