# Acme ERP REST API: contract used by this project

Acme ERP is a **fictional** ERP. This document describes only the part of its REST API that the Apex code in this repository calls. The mock in `AcmeErpMock.cls` follows this document.

## Base URL and authentication

| Item | Value |
| --- | --- |
| Base URL | `https://erp.example.com/api/v1` (stored in the Named Credentials, never in Apex) |
| Token URL | `https://erp.example.com/oauth2/token` (stored in the External Credentials) |
| Grant type | OAuth 2.0 client credentials. Each ERP company (tenant) has its own client id and secret. |
| Auth header | `Authorization: Bearer <token>`, added by Salesforce because the Named Credential has *Generate Authorization Header* enabled |

The client id and secret are typed into Setup after deploy. They are not in this repository, not in a URL and not in a custom metadata record.

## Request headers sent by `AcmeErpClient`

| Header | Example | Purpose |
| --- | --- | --- |
| `Accept` | `application/json` | Always JSON |
| `Content-Type` | `application/json` | Only when there is a body |
| `X-Company-Code` | `01` | ERP company (tenant) the request is for |
| `X-Correlation-Id` | `5b0f1c9e-...` | Same value as `IntegrationLog__c.CorrelationId__c`, so both sides can trace one transaction |
| `Idempotency-Key` | Salesforce record Id | Only on `POST /orders`. A retry with the same key returns the order already created. |

## Response envelope

Every endpoint answers with the same envelope:

```json
{
  "success": true,
  "data": {},
  "errors": [],
  "meta": { "page": 1, "pageSize": 200, "totalPages": 3, "hasMore": true }
}
```

- `meta` is present only on paged endpoints.
- **A business error can come back with HTTP 200.** The client therefore treats a response as successful only when the status is 2xx **and** `success` is not `false`.

Error example:

```json
{
  "success": false,
  "data": null,
  "errors": [ { "code": "CUSTOMER_BLOCKED", "message": "Customer blocked by finance" } ]
}
```

| HTTP status | Meaning |
| --- | --- |
| 200 / 201 | Read the envelope; `success` may still be `false` |
| 400 / 422 | Invalid payload; `errors[0].code` says why |
| 401 | Token expired or wrong client; Salesforce refreshes the token on the next call |
| 404 | Unknown resource (customer, order) |
| 429 / 503 | ERP busy or in maintenance; retry later |

## Endpoints

### `GET /customers/{customerCode}/credit`

Credit position of a customer. `customerCode` is URL-encoded.

```json
{
  "success": true,
  "data": {
    "customerCode": "C0001",
    "creditLimit": 10000.00,
    "usedAmount": 2500.00,
    "overdueAmount": 0.00,
    "maxOverdueDays": 0
  }
}
```

`maxOverdueDays` is the age, in days, of the oldest unpaid invoice past its due date.

### `POST /orders/simulate`

Prices an order without creating it. The same body is used by `POST /orders`.

Request:

```json
{
  "externalReference": "SO-00042",
  "customerCode": "C0001",
  "companyCode": "01",
  "items": [
    { "productCode": "P-100", "quantity": 2, "unitPrice": 150.00 }
  ]
}
```

Response:

```json
{
  "success": true,
  "data": {
    "itemsTotal": 300.00,
    "taxTotal": 39.00,
    "freightAmount": 15.00,
    "grandTotal": 354.00,
    "lines": [
      { "productCode": "P-100", "quantity": 2, "unitPrice": 150.00, "taxAmount": 39.00, "lineTotal": 339.00 }
    ]
  }
}
```

### `POST /orders`

Creates the order. Requires the `Idempotency-Key` header.

```json
{
  "success": true,
  "data": { "orderNumber": "ERP-5001", "status": "RECEIVED", "totalAmount": 354.00, "message": "Order received" }
}
```

### `GET /orders/{orderNumber}`

Current status of an order.

```json
{
  "success": true,
  "data": { "orderNumber": "ERP-5001", "status": "SHIPPED", "totalAmount": 354.00, "message": "Left the warehouse" }
}
```

ERP statuses and the `SalesOrder__c.Status__c` value they map to:

| ERP status | Salesforce status |
| --- | --- |
| `RECEIVED` | Submitted |
| `APPROVED` | Approved |
| `INVOICED` | Invoiced |
| `SHIPPED` | Shipped |
| `CANCELLED` | Cancelled |
| `REJECTED` | Rejected |

Any other status is logged as an error and the order is left unchanged.

### `GET /sales-targets?year={yyyy}&month={m}&page={n}&pageSize={size}`

Monthly sales targets, paged. `page` starts at 1.

```json
{
  "success": true,
  "data": [
    { "key": "01-2026-12-R01-LINEA", "salesRepCode": "R01", "productLine": "Line A", "targetAmount": 50000.00, "achievedAmount": 12000.00 }
  ],
  "meta": { "page": 1, "pageSize": 200, "totalPages": 3, "hasMore": true }
}
```

`key` is unique per company, period, sales rep and product line, and is stored in `SalesTarget__c.ErpTargetKey__c` (external Id) for upserts.
