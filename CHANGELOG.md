# Mudanças

## 1.1 (09/12/2026)

Correções na vigia (`scripts/rotina_ssd.ps1`) para dois problemas vistos no uso real. Quem já usa a 1.0 deve repetir a instalação (passo 1 do [guia](docs/guia_da_vigia.md)) para a vigia carregar a versão nova.

- **Descanso depois de rajadas de arquivos pequenos.** Na 1.0 o descanso era proporcional só aos GB gravados: 13 min para 1,5 GB, nenhum abaixo de 0,1 GB. Uma rajada com milhares de arquivos pequenos grava pouco, mas cansa o controlador. No estudo de caso, uma rajada de 12 000 arquivos (1,1 GB, 28 min a 1 MB/s) ganhou só 9,5 min de descanso e foi seguida de um reset. Agora a rajada com 2 000 arquivos trocados ou mais, ou que durou 5 min ou mais, ganha o descanso cheio (`-DescansoSeg`).
- **Rajadas menores.** `-RajadaArquivos` passou de 12 000 para 4 000.
- **Backup de arquivo oculto.** O `.~refresh.bak` de um arquivo oculto herda o atributo oculto, e a 1.0 não conseguia ler os fluxos dele (`Get-Item -Stream` sem `-Force`). O `.bak` ficava esperando para sempre ao lado do arquivo, que já estava trocado e intacto. Agora ele é conferido e apagado no ciclo seguinte, como os demais.

Os resultados do estudo de caso foram medidos com a versão 1.0.

## 1.0 (04/12/2026)

A versão usada no estudo de caso (03/11 a 04/12/2026): troca segura por cópia, vigia, instalador, limpeza de sobras e scripts de diagnóstico.
