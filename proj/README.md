# Projeto Final

Processamento de imagem e VGA

Lógica Reconfigurável (UTFPR-CT)

## Equipe

- Omar Zagonel El Laden
- Roberto Luiz Vieira Filho

## Ambiente

Quartus II 13.0.1.232 \
Altera DE2 Development and Education Board \
Cyclone II - EP2C35F672C6N

## Visão geral

O projeto consiste na implementação de um sistema embarcado híbrido (hardware e
software) para processamento digital de imagens com exibição
direta em monitor VGA. Em um computador host, uma aplicação web desenvolvida com
FastAPI permite ao usuário selecionar uma imagem, definir as dimensões de envio
(entrada de até 332x332 pixels, resultando em até 330x330 pixels processados),
configurar a operação desejada (binarização ou convolução 3x3), e também
customizar parâmetros.

## Quartus

O projeto do Quartus é baseado no projeto DE2_NET, em que o Nios e o
controlador ethernet DM9000A já são configurados no Qsys.
Foi adicionado um user hardware para o processamento e a renderização das
imagens, e os componentes não utilizados foram removidos para acelerar a
compilação.

## Servidor

O servidor Python usa FastAPI para subir um servidor que hospeda as duas
páginas HTML da interface.

Na primeira página, a imagem pode ser selecionada.
Na segunda, é possível selecionar o modo de operação (binarização ou convolução)
e os parâmetros.

O tamanho da imagem pode ser mudado, com o máximo de 332x332.
Se uma imagem maior for selecionada, o servidor realiza o redimensionamento.

Para simplificar o projeto, a imagem é convertida para grayscale, de forma que
cada pixel se torna um único byte.

Na mesma aplicação, sobe-se um servidor com socket TCP para comunicação com o Nios.
Os pixels não são enviados em sequência direta, mas em janelas deslizantes de
3x3 que o hardware processará.

Para comparação do resultado, o servidor faz o mesmo processamento localmente
e exibe ao lado a imagem original usando OpenCV.

### Binarização

A binarização transforma cada pixel ou em preto ou em branco, com base no
threshold de 0 a 255 escolhido.

### Convolução

A convolução da imagem é feita com um kernel (matriz) 3x3, que
pode ser escolhida pelo usuário, mas existem alguns já prontos para serem
selecionados, como um de detecção de bordas e aumento de nitidez.

## Payload

O payload que o servidor envia ao Nios contém um header fixo, seguido da
sequência de janelas.

Header de 15 bytes:

- [1 byte ] MODE   : 0x00 = Binarização | 0x01 = Convolução 3x3
- [1 byte ] PARAM  : Threshold (0..255) no Modo 0 | Shift (0..15) no Modo 1
- [2 bytes] PROC_W : Largura da imagem processada (W_in - 2, max 330)
- [2 bytes] PROC_H : Altura  da imagem processada (H_in - 2, max 330)
- [9 bytes] KERNEL : 9 coeficientes inteiros com sinal (int8_t) do kernel 3x3

Imagem:

- [Pacotes de até 1998 bytes] JANELAS 3x3 : Sequência de (PROC_W * PROC_H)
  janelas de 9 bytes [p00, p01, p02, p10, p11, p12, p20, p21, p22] em ordem
  linha-coluna, agrupadas em pacotes de até 222 janelas (222 * 9 = 1998 bytes).

Os dados da imagem consistem em uma sequência de janelas já ordenadas,
para posterior escrita correta no framebuffer. Cada janela é composta de 9 bytes,
um para cada pixel da janela 3x3.

## Nios

Na FPGA, o processador soft-core Nios II recebe do servidor o fluxo TCP
contendo o header e as janelas, fazendo a devida decodificação.

Na inicialização, a placa DE2 atua como cliente TCP conectando-se ao servidor,
e aguarda a resposta.

Após a leitura do header no primeiro recebimento, é feita uma escrita na interface
Avalon para configurar os parâmetros.

Em seguida, as janelas são escritas em um buffer temporário de 1998 bytes
implementado como um vetor local, de forma que a cada recebimento de parte
das janelas é feito um envio para o hardware.

Com isso, após cada recebimento as janelas são percorridas (respeitando o
tamanho da imagem), e cada janela é enviada ao hardware para processar,
através da interface Avalon.

Para o envio, é feita uma escrita simples para cada linha da matriz 3x3.
Isso torna todo o processo lento, já que são muitas escritas sequenciais não
otimizadas. Portanto, isso pode ser melhorado em projetos futuros com outras
técnicas de comunicação e com a utilização de mais módulos de hardware para
processamento paralelo (de partes diferentes da imagem).

O Nios usa o RTOS MicroC/OS-II e a pilha NicheStack TCP/IP.
Uma thread é responsável pelo recebimento de pacotes do servidor e outra para
o envio da resposta ("ok"), comunicando através de uma flag.

## Interface Avalon

- Endereço add="00" (configuração indexada pelos bits 31..24): recebe o
  modo de operação (0 = binarização, 1 = convolução 3x3), o limiar
  (threshold), o deslocamento de normalização (shift), os 9 coeficientes
  do kernel 3x3 e as dimensões da imagem processada (img_w e img_h, de
  1x1 até 330x330), zerando automaticamente o ponteiro da BRAM a cada
  novo quadro.
- Endereços add="01", "10" e "11" (Janela 3x3): recebem as 3 linhas da
  janela 3x3 atual (3 pixels de 8 bits empacotados por escrita de 32 bits).
  A escrita na terceira linha (add="11") aciona a flag síncrona s_win_ready
  para gravação automática do resultado na BRAM no ciclo seguinte.

## Processamento de imagem

Uma mesma interface do hardware de convolução foi mantida para o de binarização,
o que diminui o desempenho deste mas simplifica o design.

O hardware calcula o pixel resultante, trunca a intensidade para 3 bits, grava
diretamente em uma BRAM. A imagem processada é exibida em tempo real na
saída VGA.

Blocos de Processamento de Imagem:
 - Modo 0 - Binarização (`binarize.vhd`): Comparador combinacional de 8 bits
   aplicado sobre o pixel central (p11) da janela 3x3, saturando a saída em
   255 (quando p11 > threshold) ou 0 (caso contrário).
 - Modo 1 - Convolução 3x3 (`conv3x3.vhd`): 9 multiplicadores com sinal
   (pixel uint8 convertido para 9 bits signed x peso int8 signed, mapeados
   nos blocos DSP 9x9 da Cyclone II), árvore de somadores de 20 bits com
   sinal, extração de valor absoluto (|soma|), deslocamento a direita
   configurável (bit-shift de 0 a 15 bits) para normalização e saturação
   final em 8 bits [0, 255].

## VGA

Configuração de VGA escolhida foi a 800x600 @ 72 Hz por usar um clock de 50 MHz,
de forma que não é necessário fazer um divisor de clock.

Para renderização, usa-se um framebuffer implementado em BRAM (Block RAM) M4K
Dual-Port interna, com auto-incremento de endereço.
Seu tamanho é 330x330 com 3 bits para cada pixel (representando 8 níveis de cinza).

Esse framebuffer é percorrido a cada ciclo de clock para renderização contínua
do pixel atual, e ao mesmo tempo suporta a escrita do resultado do processamento.

Os bits de cada pixel são estendidos para preencher os 10 bits que são enviados
para o DAC (ADV7123), p.ex. `100 -> 100_100_100_1`.

A escolha pelo uso de BRAM se deve principalmente ao fato de ser bastante rápido,
mas é limitado. Com isso, foi utilizada quase toda a capacidade de BRAM da FPGA da
DE2 (EP2C35), que é de 105 blocos que totalizam 483840 bits.

A tabela abaixo mostra os parâmetros de sincronização da configuração usada.

Format         | Pixel Clk (MHz) | B: H Sync Pulse (px) | P: V Sync Pulse (px) | C: H Back Porch (px) | Q: V Back Porch (px) | E: H Front Porch (px) | S: V Front Porch (px) | D: H Active Video (px) | R: V Active Video (px) |
-------------- | --------------- | -------------------- | -------------------- | -------------------- | -------------------- | --------------------- | --------------------- | ---------------------- | ---------------------- |
800x600, 72 Hz | 50              | 120                  | 6                    | 64                   | 23                   | 56                    | 37                    | 800                    | 600                    |

### Código

O código VHDL de base para implementar a comunicação da VGA foi obtido no
portal Embarcados:

- https://embarcados.com.br/controlador-vga-parte-1/
- https://embarcados.com.br/controlador-vga-parte-2/
- https://embarcados.com.br/caracteres-ascii-com-controlador-vga-parte-3/

O módulo de sincronização foi mantido (`sync.vhd`) com a mesma funcionalidade,
mas as outras partes foram adaptadas para o DAC específico e para a
renderização de imagens.

A implementação do framebuffer teve também inspirações no código de um projeto
anterior da disciplina (Gabriel Martines).

## Decisões de projeto

### Fatiamento das Janelas 3x3 no Python e Unificação dos Modos

- Decisão: Extrair as janelas 3x3 no servidor Python antes do envio TCP,
  enviando janelas de 9 bytes tanto para convolução quanto para binarização.
- Justificativa: Retira do processador embarcado Nios II o custo de alocar a
  imagem bruta completa em RAM e de executar indexação 2D de vizinhança em
  software. Padronizar o pipeline inteiro na regra "1 janela 3x3 recebida ->
  1 pixel gravado na BRAM" elimina ramificações específicas por modo no
  protocolo TCP, no código C do Nios II e na máquina de escrita em VHDL (na
  binarização, apenas o pixel central p11 de cada janela deslizante é
  comparado, cobrindo sequencialmente todos os pixels válidos sem duplicação).

### Pacotes de 222 Janelas (1998 bytes) e Controle de Fluxo via TCP

- Decisão: Fragmentar o envio em lotes de até 222 janelas (1998 bytes), com
  um único ACK de aplicação ("ok") ao final do quadro completo.
- Justificativa: O buffer de recepção configurado no Nios II comporta até 2000
  bytes, e 1998 é o maior múltiplo exato de 9 abaixo desse limite, evitando
  que uma janela 3x3 fique partida no meio entre dois lotes. Durante o
  envio dos lotes, o próprio controle de fluxo da janela deslizante do TCP
  regula a taxa de transmissão sem perder bytes e sem o atraso
  de esperar um ACK manual a cada pacote.

### Ausência de Padding nas Bordas (Entrada até 332x332 -> Saída até 330x330)

- Decisão: Operar apenas sobre janelas 3x3 completas da imagem original,
  reduzindo a dimensão final para (W - 2) x (H - 2).
- Justificativa: Evita bordas artificiais nas extremidades da imagem (comuns em
  filtros passa-alta como Laplaciano e Sobel quando se aplica zero-padding)
  e simplifica o fatiamento. Como o framebuffer suporta até 330x330 pixels,
  a entrada aceita até 332x332 pixels, e as dimensões resultantes são salvas
  em registrador Avalon para o VGA renderizar exatamente a área válida.

### Framebuffer em BRAM M4K Dual-Port (330x330) com Truncamento para 3 bits

- Decisão: Armazenar a imagem processada internamente nos blocos M4K da FPGA
  em vez de SRAM/SDRAM externa, truncando cada pixel de 8 bits para 3 bits
  (bits 7..5) e gravando diretamente pelo VHDL com auto-incremento.
- Justificativa:
  1. Rápido
  2. Sem conflito de barramento no VGA: O sinal VGA precisa ler pixels sem
     interrupção a 50 MHz. Usar uma BRAM Dual-Port interna permite que o
     acelerador VHDL grave novos pixels na Porta A simultaneamente à leitura
     continua do controlador VGA na Porta B, sem arbitragem de memória externa.
  3. Limite físico da Cyclone II EP2C35: A FPGA possui 105 blocos M4K
     (~430 kbits). Em 8 bits/pixel, um quadro 330x330 exigiria 871,2 kbits
     (inviável internamente); truncando para os 3 bits mais significativos,
     o consumo cai para 330 * 330 * 3 = 326,7 kbits, cabendo nos blocos M4K
     sem nenhuma perda na binarização (0 -> "000", 255 -> "111") e mantendo
     8 níveis de cinza na convolução.
  4. Auto-incremento e flag s_win_ready: O próprio VHDL incrementa o endereço
     de escrita a cada janela e aguarda 1 ciclo de clock após a chegada da
     terceira linha antes de pulsar wr_en, garantindo estabilidade do caminho
     combinacional e poupando escritas extras de endereço pelo Nios II.

### Acumulador de 20 bits com Sinal, Valor Absoluto, Bit-Shift e VGA a 50 MHz

- Decisão: Somar os 9 produtos em 20 bits signed, aplicar |soma|, deslocar à
  direita (>> shift) antes de saturar em 255, e operar o VGA em 800x600 @ 72 Hz.
- Justificativa: No caso extremo (9 * 255 * -128 = -293.760), 20 bits signed
  (-524.288 a +524.287) impedem matematicamente qualquer overflow. O valor
  absoluto destaca bordas negativas em filtros derivativos, enquanto o
  bit-shift normaliza filtros de suavização (ex: Gaussiano /16 com shift=4)
  sem gastar lógica de divisão. Por fim, a resolução VGA 800x600 @ 72 Hz usa
  pixel clock exato de 50 MHz, o mesmo clock nativo da placa DE2 e do
  barramento Avalon, dispensando PLL extra e cruzamento de domínios de clock.

## Arquivos

- `hw/top.vhd`          : Top-level Avalon-MM Slave + controle BRAM + VGA.
- `hw/conv3x3.vhd`      : Bloco combinacional de convolução 3x3 com sinal.
- `hw/binarize.vhd`     : Bloco combinacional de binarização.
- `hw/pixelgen.vhd`     : Framebuffer BRAM M4K (330x330, 3 bits) e DAC.
- `hw/sync.vhd`         : Gerador de sincronismo VGA 800x600 @ 72 Hz (50 MHz).
- `hw/tb/`              : Testbenches (conv3x3_tb, top_tb).
- `sw/iniche_init.c`    : Cliente TCP no Nios II (MicroC/OS-II + NicheStack).
- `server/main.py`      : Servidor FastAPI, fatiador de janelas e socket TCP.
- `server/templates/`   : Páginas HTML de upload (index) e ajustes (config).
- `server/mock_nios.py` : Simulador local do cliente TCP da DE2 para testes.
