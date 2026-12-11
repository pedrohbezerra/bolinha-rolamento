# Bolinha – rolamento em plano inclinado

Dois apps: **Bolinha Câmera** (iPhone, filma a 240 fps) e **Bolinha Analisador** (Mac, faz a análise ao vivo).
O vídeo vai só pelo cabo USB (usbmuxd, porta 2345 do iPhone, escutando apenas em 127.0.0.1).

## Instalar / renovar
```
./build_and_install.sh          # Mac + iPhone
./build_and_install.sh mac      # só o Mac
./build_and_install.sh iphone   # só o iPhone (conta gratuita: refazer a cada 7 dias)
```
Primeiro uso no iPhone: Ajustes > Geral > VPN e Gerenciamento de Dispositivos > confiar no desenvolvedor.

## Uso
1. Ligue o iPhone no cabo e abra **Bolinha Câmera** (a transmissão começa sozinha).
   Ajuste o enquadramento, escolha a exposição (1/1000 s recomendado) e toque em **Travar**.
2. Abra **Bolinha Analisador** no Mac.
3. **Cores**: clique em Verde/Azul/Amarelo e depois sobre a cor na imagem. Confira em "Vídeo + máscaras" e ajuste a tolerância.
4. **Pista**: "Marcar início e fim" e clique nos dois pontos sobre a rampa. Confira comprimento (cm) e raio (mm).
5. Solte a bolinha. O painel mostra ângulo, v, ω, ωR/v e a classificação. "Exportar descidas em CSV" salva os dados.

## Observações
- Câmera perpendicular ao plano da rampa, olhando de lado.
- A linha que divide verde e azul precisa aparecer de lado para a câmera (o eixo de rotação apontando para a câmera); senão a rotação não é visível.
- "Frames perdidos" conta buracos na numeração (câmera, codificador ou cabo).

## Estrutura
- `project.yml` – projeto XcodeGen (gera `Bolinha.xcodeproj`)
- `Shared/` – protocolo dos pacotes
- `iOS/` – captura (AVFoundation), HEVC (VideoToolbox), servidor USB
- `Mac/` – cliente usbmuxd, decodificação, segmentação na GPU (Metal), ângulo da rampa, rastreamento, interface

## Aba "Tabela por ângulo"
- Cada descida é guardada automaticamente na linha do grau inteiro mais próximo (1° a 90°) do ângulo da rampa.
- O ângulo gravado é o detectado na rampa amarela, ou o "Informado à mão" (barra lateral, "Ângulo gravado nas medições").
- Para corrigir: selecione medições e use "Alterar ângulo…" (na lista de medições ou no detalhe do grau).
- Por grau: nº de medições, ωR/v médio, desvio, mín/máx, v média em P1–P3, quantas sem deslizamento, classificação.
- Gráfico ωR/v × ângulo (faixa verde = sem deslizamento) e conclusão: até que grau há rolamento e a partir de qual desliza.
- "Exportar CSV" salva a tabela. Tudo fica salvo junto das medições (medicoes.json).
