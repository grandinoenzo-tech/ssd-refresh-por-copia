# Guia da vigia do SSD: passo a passo

## O que ela faz

Alguns SSDs passam a ler muito devagar o dado gravado há algumas semanas, porque o firmware não renova as células. Copiar o arquivo para outro lugar do SSD resolve. A vigia faz isso sozinha, e só quando o PC está parado.

- **Quando trabalha:** só com o PC sem uso de teclado e mouse há 20 minutos, sem jogo, vídeo ou tela cheia, e com o disco calmo.
- **Quando renova:** uma vez por dia mede uma amostra e só renova se achar arquivos lentos.
- **Ritmo:** pedaços de até 1,5 GB, com 13 minutos de descanso entre eles, sem limite por dia, o que dá uns 7 GB por hora. Ajuste `-RajadaGB` e `-DescansoSeg` ao que o seu drive aguenta.
- **Se você voltar a usar o PC:** ela para em segundos e continua depois.
- **Segurança:** confere cada arquivo antes e depois de trocar. Se algo der errado (erro de conferência, reset do SSD, troca que falhou), ela **para** e espera você olhar.

**Antes de tudo:** faça um *backup* completo e conferido. A vigia regrava arquivos seus.

## 1. Instalar (uma vez só)

1. Clique no menu Iniciar e digite `PowerShell`.
2. Clique com o botão direito em "Windows PowerShell" e escolha "Executar como administrador".
3. Rode, trocando `<pasta-do-repositorio>` pelo lugar onde você baixou este repositório:

   ```powershell
   powershell -ExecutionPolicy Bypass -File "<pasta-do-repositorio>\scripts\instalar_rotina.ps1"
   ```

4. Deve aparecer: `Tudo certo: a vigia esta instalada e rodando.`

A vigia roda sem janela e volta sozinha quando você entra no Windows. Se parar por qualquer motivo, o Agendador de Tarefas a reinicia em até 1 hora. Os arquivos de controle (log, histórico, avisos) ficam na pasta do repositório.

## 2. Acompanhar (quando quiser)

Abra `rotina_status.txt` na pasta do repositório. Ele mostra:
- o que a vigia está fazendo agora, ou por que está esperando;
- a última verificação: quantos % dos arquivos antigos estavam lentos;
- quanto ela já gravou hoje;
- quantos resets o SSD teve.

O histórico completo fica em `rotina_log.txt` e `saude_ssd.csv`.

## 3. Se aparecer um aviso no `rotina_status.txt`

**"PARADA DE SEGURANCA"**

A vigia parou de propósito e não mexe em mais nada até você liberar.
1. Abra `rotina_PARADA.txt`, que diz o motivo, e, se existir, `rotina_pendencias.txt`.
2. Confira os casos citados. Nenhum arquivo é apagado nesses casos.
3. Para liberar depois de conferir, apague ou mova `rotina_PARADA.txt`.

**"ATENCAO: Ha N dias a vigia nao consegue verificar o SSD"**

Algum programa está sempre "ocupando" o PC: um vídeo pausado, um jogo aberto, algo pedindo para a tela ficar ligada. O motivo aparece no aviso. Feche esse programa antes de deixar o PC parado.

**"Ha casos para conferir em rotina_pendencias.txt"**

Confira os casos listados. Nada foi apagado.

## 4. Atualizar ou desinstalar

- **Reinstalar** (por exemplo, depois de atualizar os scripts): repita o passo 1. A vigia termina o pedaço que estiver fazendo, para e volta com a versão nova.
- **Desinstalar:** num PowerShell como administrador, rode:

  ```powershell
  powershell -ExecutionPolicy Bypass -File "<pasta-do-repositorio>\scripts\instalar_rotina.ps1" -Remover
  ```

  Ela termina o pedaço atual, finaliza as trocas pendentes e para. Nenhum arquivo seu é apagado.

## Coisas para saber

- Deixe o PC ligado e parado de vez em quando, à noite por exemplo: é quando ela trabalha.
- Não deixe o `saude_ssd.csv` aberto no Excel; prefira olhar o `rotina_status.txt`.
- Durante a troca aparecem, por pouco tempo, arquivos terminados em `.~refresh.tmp` e `.~refresh.bak` ao lado dos seus. Não apague: a vigia os remove no ciclo seguinte.
- Arquivos maiores que 4 GB não são renovados sozinhos; ficam listados em `rotina_arquivos_grandes.txt`.
- Arquivos com *hardlink* (por exemplo, bibliotecas Python compartilhadas pelo `uv` entre ambientes), protegidos (`WindowsApps`) ou em uso são pulados.
- A amostra diária também mede esses arquivos que a vigia não consegue trocar. Se forem muitos, a porcentagem de lentos fica alta mesmo depois de ela renovar tudo o que pode.
- Limitações conhecidas desta versão:
  - o *backup* (`.~refresh.bak`) de um arquivo oculto não é apagado no ciclo seguinte;
  - o descanso depois de rajadas com milhares de arquivos pequenos é mais curto do que deveria.
- Isso **contorna** o defeito, não conserta. A troca do SSD continua sendo a solução definitiva.
