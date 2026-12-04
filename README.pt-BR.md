# Salesforce ERP Integration Patterns

> Read in English: [README.md](README.md)

Projeto Salesforce DX com os padrões que uso quando o Salesforce precisa conversar com um ERP por REST: Named Credential por empresa (tenant), callout antes de DML, importação paginada com Queueables encadeados, atualização ao vivo do registro por Platform Event, regras de crédito em Custom Metadata e um log estruturado de integração. O ERP é um **Acme ERP** fictício; o contrato JSON está em [docs/erp-contract.md](docs/erp-contract.md).

## Problema

O time comercial trabalha no Salesforce, mas preço, crédito, pedidos e metas de venda ficam no ERP. O ERP atende duas empresas, cada uma com seu próprio cliente OAuth. Integrações assim costumam dar errado sempre nos mesmos pontos:

- A credencial acaba no Apex, em custom setting ou, pior, na query string da URL de token.
- Um callout feito depois de um DML falha com *You have uncommitted work pending*.
- Importar milhares de linhas numa transação só estoura heap, CPU ou o limite de callouts.
- O usuário fica recarregando a página para ver se o ERP já atualizou o pedido.
- Os limites de crédito ficam fixos no código, e mudar um percentual exige deploy.
- Quando algo falha, não sobra registro do que foi enviado e do que voltou, e a tabela de log cresce para sempre.

## Solução

| Padrão | Onde |
| --- | --- |
| **Named Credential + External Credential (OAuth client credentials), uma por empresa do ERP.** `ErpCompany__mdt` liga o código da empresa à sua Named Credential. O Apex só monta `callout:{NamedCredential}/caminho`. | `AcmeErpClient`, `ErpCompanyRegistry`, `namedCredentials/`, `externalCredentials/` |
| **Callout antes de DML.** Enviar um pedido faz simulação, consulta de crédito e criação no ERP primeiro; só depois atualiza o registro e grava os logs. | `OrderSubmissionService` |
| **Importação paginada com um Queueable que se reenfileira**, progresso guardado em um registro `SyncRun__c` e um painel LWC que acompanha a execução. | `SalesTargetSyncQueueable`, `SalesTargetSyncService`, `lwc/salesTargetSyncPanel` |
| **Platform Event para o LWC via `lightning/empApi`.** Quando o status de um pedido muda, `OrderStatusChanged__e` é publicado depois do commit e toda página de registro aberta se atualiza sozinha. | `OrderStatusService`, `lwc/orderStatusLivePanel` |
| **Simulador de pedido e checagem de limite de crédito** com os parâmetros (% de alerta, % de bloqueio, pedido mínimo, dias em atraso) em `CreditPolicy__mdt`, por empresa e com um registro Default de reserva. | `OrderSimulationService`, `CreditLimitService` |
| **Logger estruturado** (`IntegrationLog__c`) com correlation id, corpos mascarados e buffer gravado depois do último callout, mais um **batch de limpeza** que também é agendável. | `IntegrationLogger`, `IntegrationLogCleanupBatch` |
| **Testes com `HttpCalloutMock` para cada serviço**, com um único mock roteador que atende o fluxo inteiro. | `AcmeErpMock`, `*Test.cls` |

## Arquitetura

```mermaid
flowchart LR
    subgraph LWC
        SP[salesTargetSyncPanel]
        OP[orderStatusLivePanel]
    end
    subgraph Apex
        STC[SalesTargetSyncController]
        SOC[SalesOrderController]
        Q[SalesTargetSyncQueueable]
        SUB[OrderSubmissionService]
        SIM[OrderSimulationService]
        CR[CreditLimitService]
        ST[OrderStatusService]
        CL[AcmeErpClient]
        LOG[IntegrationLogger]
        B[IntegrationLogCleanupBatch]
    end
    subgraph Config["Custom Metadata"]
        CO[(ErpCompany__mdt)]
        CP[(CreditPolicy__mdt)]
        IS[(IntegrationSetting__mdt)]
    end
    NC{{"Named Credential<br/>AcmeErpCompany01 / 02"}}
    ERP[(Acme ERP REST API)]
    PE>OrderStatusChanged__e]

    SP -->|startSync / consulta getRun| STC --> Q
    Q -->|"página n: callout, depois upsert"| CL
    Q -.->|reenfileira a página n+1| Q
    OP --> SOC
    SOC --> SUB --> SIM --> CR
    SOC --> ST
    SUB --> CL
    SIM --> CL
    ST --> CL
    CL --> NC --> ERP
    CL --> CO
    CR --> CP
    ST -->|depois do DML| PE -->|empApi| OP
    CL --> LOG
    B -->|apaga logs antigos| LOG
```

Envio de pedido, passo a passo:

```mermaid
sequenceDiagram
    participant U as LWC
    participant S as OrderSubmissionService
    participant E as Acme ERP
    participant DB as Banco do Salesforce
    U->>S: submitOrder(orderId)
    S->>DB: SELECT pedido + itens (SOQL pode vir antes do callout)
    S->>E: POST /orders/simulate
    S->>E: GET /customers/{code}/credit
    alt crédito BLOCKED
        S->>DB: update do pedido (decisão + motivo)
    else APPROVED ou WARNING
        S->>E: POST /orders (Idempotency-Key = Id do registro)
        S->>DB: update do pedido (número no ERP, status, total)
    end
    S->>DB: insert dos logs do buffer
    S-->>U: SubmissionResult
```

## Decisões técnicas e armadilhas

- **Nenhum segredo chega ao Apex.** O client id e o secret do OAuth ficam no principal da External Credential e são digitados no Setup depois do deploy. Um atalho comum é montar a requisição de token na mão com `?username=...&password=...` na URL: a senha passa a aparecer em debug log, proxy e log de acesso do ERP. Aqui a plataforma busca e renova o token.
- **Multiempresa é uma Named Credential por empresa.** Cada empresa do ERP tem seu próprio cliente OAuth, então tem sua própria External Credential e Named Credential. `ErpCompany__mdt` diz qual usar; incluir uma terceira empresa é mudança de metadado, não de código.
- **Callouts primeiro, DML por último.** O Apex recusa callout depois de DML não confirmado na mesma transação. Todo serviço segue *ler → chamar o ERP → gravar*. Isso vale também para o logger: as entradas ficam em buffer e são gravadas por `IntegrationLogger.flush()` depois do último callout.
- **Não lançar exceção depois de logar.** Uma exceção não tratada desfaz a transação inteira, logs incluídos. Para erros esperados do ERP, os serviços devolvem um objeto de resultado com `success = false` e a mensagem, e assim a atualização do pedido e os logs são confirmados. Os controllers só transformam erros *inesperados* em `AuraHandledException`, com mensagem genérica.
- **HTTP 200 não é sucesso.** O ERP devolve alguns erros de negócio (por exemplo, cliente bloqueado) com HTTP 200 e `"success": false`. O `AcmeErpClient` confere os dois.
- **Idempotência na criação.** Se o `POST /orders` der timeout, o pedido pode ter sido criado mesmo assim. O Id do registro vai como `Idempotency-Key`, e uma nova tentativa devolve o pedido existente em vez de duplicar.
- **Por que Queueable que se reenfileira e não Batch.** Os dados vêm de uma API, página por página, e não de um SOQL, e cada página exige um callout. Cada execução do Queueable recebe limites novos, leva os totais para a próxima e para em `MaxChainDepth__c` se o ERP continuar respondendo `hasMore: true`.
- **Acompanhar uma cadeia pelo LWC.** Cada página roda num `AsyncApexJob` diferente, então acompanhar um único Id de job pararia na página 1. Todos os jobs atualizam o mesmo `SyncRun__c`, e o painel consulta esse registro a cada 3 segundos até ficar Completed ou Failed.
- **Platform Event depois do commit.** `OrderStatusChanged__e` usa *Publish After Commit*, então ninguém é avisado de uma mudança que foi desfeita. Todo assinante recebe os eventos de todos os pedidos; por isso o LWC filtra por `SalesOrderId__c` e chama `notifyRecordUpdateAvailable` para atualizar o Lightning Data Service.
- **Parâmetros em Custom Metadata.** `CreditPolicy__mdt` guarda % de alerta, % de bloqueio, pedido mínimo e máximo de dias em atraso, por empresa e com um registro Default. Os testes injetam registros em memória por caches `@TestVisible`, porque não dá para inserir custom metadata em teste.
- **Log é trilha de auditoria.** `IntegrationLog__c` é Private, os corpos de requisição e resposta são mascarados (`password`, `token`, `secret`...) e truncados, e todas as entradas de uma transação têm o mesmo correlation id, que também vai para o ERP. O `IntegrationLogCleanupBatch` apaga logs mais antigos que `LogRetentionDays__c`; ele respeita o compartilhamento, então deve rodar com um usuário que tenha o permission set *Acme ERP Log Admin*.
- **User mode em tudo, menos no logger.** SOQL usa `WITH USER_MODE` e DML usa `AccessLevel.USER_MODE`. O logger grava em system mode de propósito: um usuário sem acesso ao objeto de log também precisa deixar rastro.
- **User mode também exige permissão nos testes.** Campos criados pela Metadata API não recebem FLS nos perfis, então um teste que chama código em user mode como o admin do deploy falha com *No such column*. Os testes criam um usuário com os dois permission sets e rodam dentro de `System.runAs`, que é como o código roda em produção.
- **Testes sem encadeamento.** Teste Apex não encadeia Queueables, então durante o teste o `SalesTargetSyncQueueable` guarda o próximo job num campo `@TestVisible` e os testes conferem esse campo.

## Como fazer o deploy

Pré-requisitos: Salesforce CLI (`sf`) e uma org onde você possa fazer deploy (Developer Edition ou scratch org bastam).

1. Clone e autentique:

   ```bash
   git clone https://github.com/CarolDekker/salesforce-erp-integration-patterns.git
   cd salesforce-erp-integration-patterns
   sf org login web --alias erp-patterns
   ```

2. Faça o deploy e rode os testes:

   ```bash
   sf project deploy start --source-dir force-app --target-org erp-patterns --test-level RunLocalTests
   ```

3. Em **Setup → Named Credentials → External Credentials**, abra `AcmeErpCompany01` e `AcmeErpCompany02`, edite o principal `ErpServiceUser` e informe o client id e o secret de cada empresa. Se você tiver um ERP de verdade, aponte as Named Credentials e a URL de token para ele; `erp.example.com` é só um exemplo.

4. Atribua os permission sets:

   ```bash
   sf org assign permset --name AcmeErpIntegration --target-org erp-patterns
   sf org assign permset --name AcmeErpLogAdmin --target-org erp-patterns
   ```

5. Não há nada para posicionar à mão: o deploy já leva a **Sales Order Record Page** (com **Order Status (Live)** na barra lateral, definida como padrão da org por um override de View) e a página de App **Sales Target Sync** com aba própria.

6. Agende a limpeza dos logs (todo dia às 02:00):

   ```bash
   sf apex run --file scripts/apex/schedule-log-cleanup.apex --target-org erp-patterns
   ```

Percentuais de crédito, tamanho de página, timeout, profundidade da cadeia, nível de log e retenção são alterados em **Setup → Custom Metadata Types**, sem deploy.

## Verificação

O Acme ERP não existe: ele é **simulado**. Os testes Apex respondem a todos os callouts com o `AcmeErpMock`, um `HttpCalloutMock` com roteamento que devolve o JSON descrito em [docs/erp-contract.md](docs/erp-contract.md), incluindo envelopes de erro, HTTP 500 e timeout. Nenhum teste chega a um servidor real.

Resultado numa org pessoal Developer Edition:

| Verificação | Resultado |
| --- | --- |
| Deploy de `force-app` | 124 de 124 componentes, 0 erros |
| Testes Apex (`RunLocalTests`) | 87 de 87 aprovados |
| Cobertura Apex da org | 97% (todas as classes com 81% ou mais) |
| Salesforce Code Analyzer | nenhum achado crítico ou alto |

As páginas Lightning, o layout do Integration Log e suas list views entraram depois, com o mesmo processo (validar primeiro e depois quick deploy). Na org, as Named Credentials continuam apontando para o placeholder `erp.example.com`, sem client secret. Por isso os botões **Simulate** e **Submit to ERP** mostram uma mensagem amigável de "ERP unreachable" e gravam o request, a mensagem e o stack trace em `IntegrationLog__c`. É o caminho de erro funcionando como planejado; para um ERP real basta informar a URL e o cliente OAuth nas External Credentials.

## Estrutura

```
force-app/main/default/
├── classes/
│   ├── AcmeErpClient            cliente HTTP: Named Credential, headers, checagem do envelope, log
│   ├── AcmeErpException         erro do ERP com status HTTP e código de erro do ERP
│   ├── ErpCompanyRegistry       código da empresa → ErpCompany__mdt (tenant → Named Credential)
│   ├── IntegrationSettings      acesso tipado a IntegrationSetting__mdt
│   ├── IntegrationLogger        logger estruturado com buffer
│   ├── IntegrationLogCleanupBatch  batch + schedulable de retenção de log
│   ├── CreditLimitService       posição de crédito do ERP + decisão pela política
│   ├── OrderSimulationService   POST /orders/simulate + checagem de crédito
│   ├── OrderSubmissionService   criação do pedido com callout antes de DML
│   ├── OrderStatusService       atualização de status + OrderStatusChanged__e
│   ├── SalesOrderSelector       consultas em user mode
│   ├── SalesOrderController     métodos do LWC do painel de pedido
│   ├── SalesTargetSyncService   busca da página, upsert, progresso da execução
│   ├── SalesTargetSyncQueueable importação paginada que se reenfileira
│   ├── SalesTargetSyncController métodos do LWC do painel de sincronização
│   ├── AcmeErpMock              HttpCalloutMock roteador (teste)
│   ├── TestDataFactory          dados de teste e custom metadata em memória (teste)
│   └── *Test                    uma classe de teste para cada classe acima
├── customMetadata/              ErpCompany (01, 02), CreditPolicy (Default, 02), IntegrationSetting (Default)
├── externalCredentials/         AcmeErpCompany01, AcmeErpCompany02 (OAuth client credentials)
├── flexipages/                  SalesOrderRecordPage (página de registro), SalesTargetSync (página de App)
├── layouts/                     layout do Integration Log (HTTP, mensagem, payload)
├── namedCredentials/            AcmeErpCompany01, AcmeErpCompany02
├── lwc/
│   ├── orderStatusLivePanel     simular, enviar, atualizar + atualização ao vivo via empApi
│   └── salesTargetSyncPanel     inicia a importação paginada e acompanha o progresso
├── objects/
│   ├── Account                  ErpCustomerCode__c, CompanyCode__c
│   ├── SalesOrder__c, SalesOrderItem__c
│   ├── SalesTarget__c, SyncRun__c
│   ├── IntegrationLog__c        list views All e Errors
│   ├── OrderStatusChanged__e    platform event
│   └── ErpCompany__mdt, CreditPolicy__mdt, IntegrationSetting__mdt
├── permissionsets/              AcmeErpIntegration, AcmeErpLogAdmin
└── tabs/                        Sales Orders, Sales Targets, Sales Target Sync, Sync Runs, Integration Logs
docs/erp-contract.md             contrato JSON do Acme ERP
scripts/apex/                    schedule-log-cleanup.apex
```
