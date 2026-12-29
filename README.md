# Alfinete

App pessoal para iPhone: toque no mapa, coloque um alfinete e o iPhone passa a informar aquela posição para os apps.

- `core/`: conexão com o serviço de simulação de localização da Apple, em Rust, sobre a biblioteca [idevice](https://github.com/jkcoxson/idevice) (MIT)
- `App/`: interface em SwiftUI
- `.github/workflows/ipa.yml`: compila em um Mac do GitHub e entrega `Alfinete.ipa` sem assinatura

O IPA fica em Actions > última execução > Artifacts.
