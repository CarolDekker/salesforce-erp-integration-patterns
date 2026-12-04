# Salesforce ERP Integration Patterns

> Leia em português: [README.pt-BR.md](README.pt-BR.md)

A Salesforce DX project with the patterns I use when Salesforce has to talk to an ERP over REST: Named Credentials per tenant, callouts before DML, paged imports with chained Queueables, live record updates through Platform Events, credit rules in Custom Metadata and a structured integration log. The ERP is a fictional **Acme ERP**; its JSON contract is in [docs/erp-contract.md](docs/erp-contract.md).

## Problem

A sales team works in Salesforce, but prices, credit, orders and sales targets live in the ERP. The ERP serves two companies (tenants), each with its own OAuth client. Integrations like this tend to go wrong in the same places:

- Credentials end up in Apex, in custom settings or, worse, in the query string of a token URL.
- A callout made after a DML statement fails with *You have uncommitted work pending*.
- Importing thousands of rows in one transaction hits heap, CPU or callout limits.
- Users keep reloading the page to see whether the ERP has updated an order.
- Credit thresholds are hard-coded, so changing a percentage needs a deploy.
- When something fails there is no trace of what was sent and what came back, and the logs table grows forever.

## Solution

| Pattern | Where |
| --- | --- |
| **Named Credential + External Credential (OAuth client credentials), one per ERP company.** `ErpCompany__mdt` maps a company code to its Named Credential. Apex only ever builds `callout:{NamedCredential}/path`. | `AcmeErpClient`, `ErpCompanyRegistry`, `namedCredentials/`, `externalCredentials/` |
| **Callout before DML.** Submitting an order runs simulation, credit check and order creation in the ERP first, then updates the record and writes the logs. | `OrderSubmissionService` |
| **Paged import with a self-re-enqueuing Queueable**, progress kept on a `SyncRun__c` record, and an LWC panel that follows the run. | `SalesTargetSyncQueueable`, `SalesTargetSyncService`, `lwc/salesTargetSyncPanel` |
| **Platform Event to LWC through `lightning/empApi`.** When an order status changes, `OrderStatusChanged__e` is published after commit and every open record page refreshes itself. | `OrderStatusService`, `lwc/orderStatusLivePanel` |
| **Order simulator and credit limit check** with thresholds (warning %, block %, minimum order, overdue days) in `CreditPolicy__mdt`, per company with a Default fallback. | `OrderSimulationService`, `CreditLimitService` |
| **Structured logger** (`IntegrationLog__c`) with correlation id, masked bodies and a buffer flushed after the last callout, plus a **cleanup batch** that is also schedulable. | `IntegrationLogger`, `IntegrationLogCleanupBatch` |
| **`HttpCalloutMock` tests for every service**, with one routing mock that serves a whole flow. | `AcmeErpMock`, `*Test.cls` |

## Architecture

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

    SP -->|startSync / poll getRun| STC --> Q
    Q -->|"page n: callout, then upsert"| CL
    Q -.->|re-enqueue page n+1| Q
    OP --> SOC
    SOC --> SUB --> SIM --> CR
    SOC --> ST
    SUB --> CL
    SIM --> CL
    ST --> CL
    CL --> NC --> ERP
    CL --> CO
    CR --> CP
    ST -->|after DML| PE -->|empApi| OP
    CL --> LOG
    B -->|delete old logs| LOG
```

Order submission, step by step:

```mermaid
sequenceDiagram
    participant U as LWC
    participant S as OrderSubmissionService
    participant E as Acme ERP
    participant DB as Salesforce DB
    U->>S: submitOrder(orderId)
    S->>DB: SELECT order + items (SOQL is fine before callouts)
    S->>E: POST /orders/simulate
    S->>E: GET /customers/{code}/credit
    alt credit BLOCKED
        S->>DB: update order (decision + reason)
    else APPROVED or WARNING
        S->>E: POST /orders (Idempotency-Key = record Id)
        S->>DB: update order (ERP number, status, total)
    end
    S->>DB: insert buffered logs
    S-->>U: SubmissionResult
```

## Technical decisions and gotchas

- **No secret ever reaches Apex.** The OAuth client id and secret live in the External Credential principal and are typed in Setup after deploy. A common shortcut is to build the token request yourself with `?username=...&password=...` in the URL: the password then shows up in debug logs, proxies and the ERP's access logs. Here the platform fetches and refreshes the token.
- **Multi-tenant means one Named Credential per tenant.** Each ERP company has its own OAuth client, so each has its own External Credential and Named Credential. `ErpCompany__mdt` says which one to use; adding a third company is a metadata change, not a code change.
- **Callouts first, DML last.** Apex refuses a callout after uncommitted DML in the same transaction. Every service is ordered as *read → call the ERP → write*. That also covers the logger: entries are buffered and written by `IntegrationLogger.flush()` after the last callout.
- **Do not throw after logging.** An uncaught exception rolls back the whole transaction, logs included. The services return result objects with `success = false` and a message for expected ERP errors, so the order update and the logs are committed. The controllers only turn *unexpected* errors into `AuraHandledException` with a generic message.
- **HTTP 200 is not success.** The ERP reports some business errors (for example a blocked customer) with HTTP 200 and `"success": false`. `AcmeErpClient` checks both.
- **Idempotency on create.** If `POST /orders` times out, the order may still have been created. The Salesforce record Id is sent as `Idempotency-Key`, so a retry returns the existing order instead of creating a duplicate.
- **Why a self-re-enqueuing Queueable and not a Batch.** The data comes from an API page by page, not from a SOQL query, and every page needs a callout. Each Queueable execution gets fresh limits, carries the running totals to the next one and stops at `MaxChainDepth__c` if the ERP keeps answering `hasMore: true`.
- **Following a chain from LWC.** Every page runs in a different `AsyncApexJob`, so polling one job Id would stop after page 1. All jobs update the same `SyncRun__c`, and the panel polls that record every 3 seconds until it is Completed or Failed.
- **Platform Event after commit.** `OrderStatusChanged__e` uses *Publish After Commit*, so subscribers never hear about a change that was rolled back. Every subscriber receives every order's events, so the LWC filters on `SalesOrderId__c` and calls `notifyRecordUpdateAvailable` to refresh Lightning Data Service.
- **Thresholds in Custom Metadata.** `CreditPolicy__mdt` holds warning %, block %, minimum order and maximum overdue days, per company with a Default record. Tests inject in-memory records through `@TestVisible` caches, because custom metadata cannot be inserted in tests.
- **Logs are an audit trail.** `IntegrationLog__c` is Private, request and response bodies are masked (`password`, `token`, `secret`...) and truncated, and all entries of a transaction share a correlation id that is also sent to the ERP. `IntegrationLogCleanupBatch` deletes logs older than `LogRetentionDays__c`; it enforces sharing, so it should run as a user with the *Acme ERP Log Admin* permission set.
- **User mode everywhere except the logger.** SOQL uses `WITH USER_MODE` and DML uses `AccessLevel.USER_MODE`. The logger writes in system mode on purpose: a user without access to the log object must still leave a trace.
- **User mode needs permissions in tests too.** Fields deployed through the Metadata API get no field-level security on profiles, so a test that calls user-mode code as the deploying admin fails with *No such column*. The tests create a user with the two permission sets and run inside `System.runAs`, which is also how the code runs in production.
- **Queueable chaining in tests.** Apex tests cannot chain Queueables, so `SalesTargetSyncQueueable` keeps the next job in a `@TestVisible` field during tests and the tests assert on it.

## How to deploy

Prerequisites: Salesforce CLI (`sf`) and an org you can deploy to (a Developer Edition or scratch org is enough).

1. Clone and authenticate:

   ```bash
   git clone https://github.com/CarolDekker/salesforce-erp-integration-patterns.git
   cd salesforce-erp-integration-patterns
   sf org login web --alias erp-patterns
   ```

2. Deploy and run the tests:

   ```bash
   sf project deploy start --source-dir force-app --target-org erp-patterns --test-level RunLocalTests
   ```

3. In **Setup → Named Credentials → External Credentials**, open `AcmeErpCompany01` and `AcmeErpCompany02`, edit the `ErpServiceUser` principal and enter the client id and secret of each ERP company. Point the Named Credentials and the token URL to your ERP if you have a real one; `erp.example.com` is a placeholder.

4. Assign the permission sets:

   ```bash
   sf org assign permset --name AcmeErpIntegration --target-org erp-patterns
   sf org assign permset --name AcmeErpLogAdmin --target-org erp-patterns
   ```

5. Nothing to place by hand: the deploy includes the **Sales Order Record Page** (with **Order Status (Live)** in the sidebar, set as the org default through a View override) and the **Sales Target Sync** app page with its own tab.

6. Schedule the log cleanup (daily at 02:00):

   ```bash
   sf apex run --file scripts/apex/schedule-log-cleanup.apex --target-org erp-patterns
   ```

Thresholds, page size, timeout, chain depth, log level and retention are edited in **Setup → Custom Metadata Types** without a deploy.

## Verification

The Acme ERP does not exist: it is **simulated**. The Apex tests answer every callout with `AcmeErpMock`, a routing `HttpCalloutMock` that returns the JSON described in [docs/erp-contract.md](docs/erp-contract.md), including error envelopes, HTTP 500 and timeouts. No test reaches a real server.

Result on a personal Developer Edition org:

| Check | Result |
| --- | --- |
| Deploy of `force-app` | 124 of 124 components, 0 errors |
| Apex tests (`RunLocalTests`) | 87 of 87 passed |
| Org-wide Apex coverage | 97% (every class at 81% or more) |
| Salesforce Code Analyzer | no critical or high findings |

The Lightning pages, the Integration Log layout and its list views were added afterwards and deployed the same way (validate first, then quick deploy). In the org, the Named Credentials still point to the `erp.example.com` placeholder with no client secret, so the **Simulate** and **Submit to ERP** buttons show a friendly "ERP unreachable" message and write the request, message and stack trace to `IntegrationLog__c`. That is the error path working as designed; a real ERP only needs its URL and OAuth client in the External Credentials.

## Structure

```
force-app/main/default/
├── classes/
│   ├── AcmeErpClient            HTTP client: Named Credential, headers, envelope check, logging
│   ├── AcmeErpException         ERP error with HTTP status and ERP error code
│   ├── ErpCompanyRegistry       company code → ErpCompany__mdt (tenant → Named Credential)
│   ├── IntegrationSettings      typed access to IntegrationSetting__mdt
│   ├── IntegrationLogger        buffered structured logger
│   ├── IntegrationLogCleanupBatch  batch + schedulable log retention
│   ├── CreditLimitService       credit snapshot from the ERP + policy decision
│   ├── OrderSimulationService   POST /orders/simulate + credit check
│   ├── OrderSubmissionService   callout-before-DML order creation
│   ├── OrderStatusService       status refresh + OrderStatusChanged__e
│   ├── SalesOrderSelector       user-mode queries
│   ├── SalesOrderController     LWC entry points for the order panel
│   ├── SalesTargetSyncService   page fetch, upsert, run progress
│   ├── SalesTargetSyncQueueable self-re-enqueuing paged import
│   ├── SalesTargetSyncController LWC entry points for the sync panel
│   ├── AcmeErpMock              routing HttpCalloutMock (test)
│   ├── TestDataFactory          test data and in-memory custom metadata (test)
│   └── *Test                    one test class per class above
├── customMetadata/              ErpCompany (01, 02), CreditPolicy (Default, 02), IntegrationSetting (Default)
├── externalCredentials/         AcmeErpCompany01, AcmeErpCompany02 (OAuth client credentials)
├── flexipages/                  SalesOrderRecordPage (record page), SalesTargetSync (app page)
├── layouts/                     Integration Log layout (HTTP, message, payload)
├── namedCredentials/            AcmeErpCompany01, AcmeErpCompany02
├── lwc/
│   ├── orderStatusLivePanel     simulate, submit, refresh + empApi live updates
│   └── salesTargetSyncPanel     start the paged import and follow its progress
├── objects/
│   ├── Account                  ErpCustomerCode__c, CompanyCode__c
│   ├── SalesOrder__c, SalesOrderItem__c
│   ├── SalesTarget__c, SyncRun__c
│   ├── IntegrationLog__c        list views All and Errors
│   ├── OrderStatusChanged__e    platform event
│   └── ErpCompany__mdt, CreditPolicy__mdt, IntegrationSetting__mdt
├── permissionsets/              AcmeErpIntegration, AcmeErpLogAdmin
└── tabs/                        Sales Orders, Sales Targets, Sales Target Sync, Sync Runs, Integration Logs
docs/erp-contract.md             Acme ERP JSON contract
scripts/apex/                    schedule-log-cleanup.apex
```
