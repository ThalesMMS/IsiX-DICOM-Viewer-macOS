# IsiXAIReport — rascunho de TC por IA

Plugin nativo em Swift 6 para o `IsiXPluginKit`. Exporta a fase selecionada de
uma série de TC como NIfTI, pede uma revisão volumétrica a um modelo da OpenAI
com Code Interpreter e apresenta um rascunho editável com achados localizáveis.
O modelo padrão é `gpt-6.3-astra`. A conversão, a interface e as ROIs são código
local; não é necessário instalar Python, MedGemma, NV-Reason-CT ou pesos de IA.

Esta implementação reproduz o fluxo funcional demonstrado por Antoine Rosset,
sem utilizar o código do plugin do OsiriX. É um protótipo para investigação e
revisão assistida: a compilação e os testes de transporte/geometria não medem a
acurácia clínica do modelo. Não é incluído automaticamente nas distribuições
do IsiX nem declara certificação para diagnóstico.

## Requisitos

- macOS 15 ou posterior.
- Uma versão do IsiX que carregue `.isixplugin` e ofereça as capacidades
  `viewer.volume`, `roi.identity`, `roi.attributes`, `roi.color`, `report` e
  `task.indeterminate`. Elas estão disponíveis na base do repositório usada
  por este plugin; confira a tabela de capacidades em
  [IsiXPluginKit/README.md](../../IsiXPluginKit/README.md).
- A distribuição da Mac App Store não carrega plugins.
- Conta da API da OpenAI com acesso ao modelo escolhido e Code Interpreter.
  A API é cobrada separadamente da assinatura do ChatGPT.
- Para compilar: Xcode com ferramentas de linha de comando e Python 3.
  Python participa apenas do build, não da execução local do plugin.

## Compilar e testar

Na raiz do repositório, em um Mac:

```sh
python3 Plugins/IsiXAIReport/build.py --arch universal --test
```

O comando compila o SDK isoladamente, exporta sua interface pública e produz:

- `build/IsiXAIReport/IsiXAIReport.isixplugin`
- `build/IsiXAIReport/IsiXAIReport.isixplugin.zip`

O binário universal contém arm64 e x86_64. Para compilar apenas Apple Silicon,
use `--arch arm64`. Para usar um SDK já exportado, acrescente
`--sdk /caminho/para/pasta-do-sdk`. O bundle é assinado ad hoc por padrão;
`--identity 'Developer ID Application: ...'` permite usar uma identidade local.
O script não notariza nem instala o plugin. Ele liga o framework do aplicativo
e não inclui uma cópia própria do `IsiXPluginKit`.

O workflow `.github/workflows/ai-report-plugin.yml` executa o mesmo build no
macOS e publica o ZIP como artefato de Actions. Os testes usam volumes
sintéticos e respostas HTTP simuladas: não precisam de chave, acesso à API ou
exames de pacientes. Testam cabeçalho/voxels NIfTI, geometria invertida/oblíqua,
recusa de volumes irregulares, vínculo ao viewer, limites das coordenadas,
sequência da API, falhas e limpeza. A interface e a integração com um viewer
real ainda exigem o teste manual descrito abaixo.

## Instalar e usar

1. Copie `IsiXAIReport.isixplugin` para
   `~/Library/Application Support/IsiX/Plugins/` e reinicie o IsiX.
2. Confira o estado na janela de plugins. Se a versão do aplicativo não
   reconhecer uma capacidade exigida, ela recusará o plugin e mostrará o motivo.
3. Abra a série de TC e selecione a fase que deseja analisar.
4. No menu de plugins de relatório, escolha **Rascunho de TC por IA…**.
5. Informe a chave da API. **Salvar chave** a guarda explicitamente no Keychain
   do macOS; deixar de salvar a mantém apenas na memória da janela. A chave
   nunca vai para `UserDefaults`, arquivos de configuração ou logs do plugin.
6. Acrescente o contexto clínico, se necessário, sem identificadores. Confira
   o modelo, autorize o envio e clique em **Analisar série**.
7. Revise o rascunho e os achados. Selecionar um achado cria sua ROI e leva ao
   corte correspondente. **Adicionar ROIs** marca os achados localizados de uma
   vez; repeti-lo não duplica as marcações. **Remover ROIs da análise** remove
   apenas os identificadores criados por aquela janela.
8. Edite e copie o texto ou exporte Markdown/JSON. O Markdown preserva suas
   alterações; o JSON contém o resultado estruturado original do modelo.

Uma nova análise remove as ROIs da execução anterior daquela janela. Fechar
a janela cancela a operação e tenta remover suas ROIs enquanto a série original
continua acessível. Fechar ou substituir a série invalida ações sobre
ela, mas mantém o texto disponível para cópia/exportação enquanto a janela do
relatório estiver aberta. Se a série já estiver inacessível, marcações que o
viewer tenha persistido podem exigir remoção manual. O plugin não insere automaticamente o texto em um
laudo oficial e não envia arquivos a outros aplicativos.

## Como funciona

1. **Snapshot local.** `viewer.volume(phase:)` fornece uma cópia dos voxels,
   geometria e atributos. O processamento pesado ocorre fora da thread da UI.
2. **NIfTI.** Um exportador Swift/zlib grava `.nii.gz` float32 little endian em
   blocos, preservando coluna/linha/corte do SDK e valores de modalidade já
   reescalados. Não reduz a resolução nem reaplica slope/intercept.
3. **Envio.** O cliente usa HTTPS para `api.openai.com`: Files API, container
   explícito e Responses API em background com Code Interpreter. O documento
   de resposta tem um JSON Schema estrito. Um resultado só é aceito após uma
   resposta concluída com pelo menos uma execução concluída de Code Interpreter.
4. **Revisão.** O prompt pede janelas relevantes, amostragem sistemática,
   inspeção dirigida e MPR quando útil, além de limitações e cortes revisados.
   Isso orienta o modelo; não garante que todos os voxels foram examinados.
5. **Vínculo e ROIs.** O cliente valida o identificador aleatório do volume,
   os tipos, as listas e todos os limites. O plugin valida novamente o viewer,
   a fase, a série, os SOPs e a geometria antes de navegar ou criar ROIs.

### Coordenadas

`x` é a coluna, `y` a linha e `z` o corte original do SDK, todos com base zero.
Uma caixa contém `x`, `y`, `w`, `h`, com extremos `(x, y)` e `(x+w, y+h)` em
centros de pixels. A interface mostra `z+1`. O plugin nunca usa `InstanceNumber`
para localizar um achado e nunca procura o viewer que estiver na frente para
aplicar um resultado antigo.

O `sform` NIfTI converte LPS em RAS e preserva orientação oblíqua, ordem
descendente dos cortes e shear uniforme. A origem física original é removida.
O `qform` permanece desativado, pois não representa shear. Pilhas com orientação,
espaçamento ou posições irregulares são recusadas em vez de reamostradas
silenciosamente. Caixas de montagens, imagens reduzidas ou MPR devem ser
convertidas pelo modelo para as coordenadas originais antes da resposta.

As caixas são localizadores. Não são segmentações, contornos ou medidas
automáticas de lesão. Um achado sem coordenadas confiáveis pode ser retornado
com `location: null` e continua disponível no relatório.

### Dados e ciclo de vida

O arquivo enviado contém voxels e geometria relativa. Seu nome é aleatório;
campos textuais NIfTI ficam vazios. Nomes, datas, UIDs DICOM, caminhos locais e
origem absoluta não são anexados ao volume nem ao descriptor. Os UIDs são
mantidos no binding **local**, para impedir a aplicação em outra série.
Isso não constitui anonimização completa: anatomia, inscrições presentes nos
próprios pixels e contexto digitado podem identificar uma pessoa. Use exames
autorizados para processamento externo.

O diretório temporário local é privado (`0700`, arquivo `0600`) e removido ao
terminar, falhar ou cancelar. O arquivo remoto recebe expiração de uma hora e
o container expira após 20 minutos de inatividade. O cliente tenta cancelar a
resposta pendente e apagar resposta, container e arquivo, independentemente
do êxito das outras exclusões. Falhas de limpeza são informadas. Essas chamadas
não substituem as políticas de retenção do provedor; background usa
`store: true`, portanto o fluxo não é apropriado para uma exigência de ZDR.
Se a conexão cair durante a criação de um recurso antes de o cliente receber
seu identificador, não é possível excluí-lo explicitamente por esta execução;
as expirações configuradas para arquivo e container continuam sendo relevantes.

O cancelamento é cooperativo, inclui as operações de rede e a compressão, e
pode levar alguns segundos enquanto a limpeza remota termina. Encerrar à força
o aplicativo ou o computador impede a limpeza local no encerramento daquele
processo. O limite conservador do arquivo comprimido é 512 MB.

## Limites técnicos desta versão

- Uma fase de uma série de TC escalar por análise. Não correlaciona várias
  séries, fases contrastadas, exames anteriores ou resultados laboratoriais.
- Não aceita volumes SUV/RGB, geometria irregular nem mistura de séries.
- O SDK fornece unidades de modalidade, mas não expõe `RescaleType`; uma TC
  derivada com unidades diferentes de HU exige avaliação antes do uso.
- O SDK não fornece um token de versão dos pixels em `IsiXVolume`. Alterações
  de identidade, atributos e geometria são detectadas; uma edição dos pixels
  que preserve todos esses campos pode não ser detectada. Não modifique os
  pixels da série durante a análise.
- A lista de cortes e janelas é declarada pelo modelo. Ela não é um registro
  independente de cada imagem efetivamente examinada.
- O modelo e seu acesso à ferramenta dependem da conta e da API. Configurar
  outro identificador não garante equivalência, suporte ao schema ou desempenho.
- Não há avaliação clínica de sensibilidade, especificidade, lateralidade ou
  completude dos laudos. A semelhança com a demonstração é funcional.

## Verificação manual no IsiX

Use primeiro uma série sintética ou previamente desidentificada e autorizada:

- Confirme que o plugin aparece e abre a janela sem iniciar uma requisição.
- Faça uma análise e confronte os voxels, a lateralidade e os cortes das caixas
  com o viewer; repita com uma série em ordem inversa e uma oblíqua.
- Clique duas vezes no mesmo achado, adicione todas as ROIs e confirme que não
  há duplicação. Crie também uma ROI manual e confirme que ela é preservada
  ao remover as marcações da análise.
- Cancele durante upload e durante polling. Verifique o fim da tarefa e os
  eventuais avisos de limpeza. Não use a ausência de aviso como auditoria da
  retenção do provedor.
- Troque/feche a série durante a execução e confirme que não são criadas ROIs
  na nova série. Teste a mudança de fase e retorne à fase de origem.
- Edite o rascunho, copie e exporte. O texto deve refletir a edição; o JSON
  deve preservar os achados originais.

## Referências de implementação

- [IsiXPluginKit](../../IsiXPluginKit/README.md)
- [OpenAI Code Interpreter](https://developers.openai.com/api/docs/guides/tools-code-interpreter)
- [OpenAI Responses API](https://developers.openai.com/api/reference/resources/responses/)
- [OpenAI data controls](https://developers.openai.com/api/docs/guides/your-data)
- [NIfTI-1 header](https://nifti.nimh.nih.gov/nifti-1/documentation/nifti1fields.html)

Licença: LGPL-3.0-only, conforme `COPYING.LESSER` na raiz do repositório.
