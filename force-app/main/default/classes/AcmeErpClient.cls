/**
 * HTTP client for the Acme ERP REST API.
 *
 * - The endpoint is always callout:{NamedCredential}{path}. The Named Credential holds the
 *   base URL and the External Credential holds the OAuth client, so no URL, user name,
 *   password or token ever appears in Apex, in a query string or in a log.
 * - One client instance talks to one ERP company (tenant). The company code picks the
 *   Named Credential from ErpCompany__mdt and is also sent as the X-Company-Code header.
 * - A response is successful only when the HTTP status is 2xx AND the envelope does not
 *   say success=false. The ERP answers some business errors with HTTP 200.
 * - Every call is logged through IntegrationLogger (buffered, written on flush()).
 */
public with sharing class AcmeErpClient {
    private static final String CALLOUT_PREFIX = 'callout:';
    private static final String HEADER_ACCEPT = 'Accept';
    private static final String HEADER_CONTENT_TYPE = 'Content-Type';
    private static final String HEADER_COMPANY = 'X-Company-Code';
    private static final String HEADER_CORRELATION = 'X-Correlation-Id';
    private static final String JSON_CONTENT_TYPE = 'application/json';
    private static final String SOURCE = 'AcmeErpClient.send';

    private final ErpCompany__mdt company;

    /** Parsed ERP response envelope. */
    public class Response {
        /** HTTP status code. */
        public Integer statusCode;
        /** Raw JSON body, for typed deserialization by the caller. */
        public String body;
        /** Untyped envelope: success, data, errors, meta. */
        public Map<String, Object> envelope;

        /**
         * @return the meta block (paging information), or an empty map
         */
        public Map<String, Object> getMeta() {
            Object meta = envelope?.get('meta');
            return meta instanceof Map<String, Object> ? (Map<String, Object>) meta : new Map<String, Object>();
        }
    }

    /**
     * @param companyCode ERP company code; must be active in ErpCompany__mdt
     * @throws AcmeErpException when the company is not configured or inactive
     * @example
     * AcmeErpClient client = new AcmeErpClient('01');
     * AcmeErpClient.Response response = client.get('/customers/C001/credit', 'GetCredit', null);
     */
    public AcmeErpClient(String companyCode) {
        this.company = ErpCompanyRegistry.getActiveCompany(companyCode);
    }

    /**
     * @return the ERP company code this client calls
     */
    public String getCompanyCode() {
        return company.CompanyCode__c;
    }

    /**
     * Sends a GET request.
     * @param path resource path starting with /, query string already encoded
     * @param operation business operation name used in the log
     * @param relatedRecordId Salesforce record the call is about, may be null
     * @return parsed response
     * @throws AcmeErpException on transport, HTTP or business errors
     */
    public Response get(String path, String operation, Id relatedRecordId) {
        return send('GET', path, null, operation, relatedRecordId, null);
    }

    /**
     * Sends a POST request with a JSON body.
     * @param path resource path starting with /
     * @param payload object serialized to JSON
     * @param operation business operation name used in the log
     * @param relatedRecordId Salesforce record the call is about, may be null
     * @param extraHeaders additional headers such as Idempotency-Key, may be null
     * @return parsed response
     * @throws AcmeErpException on transport, HTTP or business errors
     */
    public Response post(String path, Object payload, String operation, Id relatedRecordId, Map<String, String> extraHeaders) {
        return send('POST', path, JSON.serialize(payload, true), operation, relatedRecordId, extraHeaders);
    }

    private Response send(String method, String path, String body, String operation, Id relatedRecordId, Map<String, String> extraHeaders) {
        HttpRequest request = buildRequest(method, path, body, extraHeaders);
        IntegrationLogger.CalloutEntry entry = newLogEntry(request, operation, relatedRecordId);

        Long startedAt = System.currentTimeMillis();
        HttpResponse httpResponse;
        try {
            httpResponse = new Http().send(request);
        } catch (CalloutException calloutError) {
            entry.durationMs = System.currentTimeMillis() - startedAt;
            entry.isError = true;
            entry.message = 'Acme ERP unreachable: ' + calloutError.getMessage();
            IntegrationLogger.logCallout(entry);
            throw new AcmeErpException(entry.message, calloutError);
        }
        entry.durationMs = System.currentTimeMillis() - startedAt;
        entry.statusCode = httpResponse.getStatusCode();
        entry.responseBody = httpResponse.getBody();

        Response response = new Response();
        response.statusCode = httpResponse.getStatusCode();
        response.body = httpResponse.getBody();
        response.envelope = parseEnvelope(response.body);

        ErpError erpError = findError(response);
        entry.isError = erpError != null;
        entry.message = erpError == null ? method + ' ' + path + ' OK' : erpError.message;
        IntegrationLogger.logCallout(entry);

        if (erpError != null) {
            throw new AcmeErpException(erpError.message).withDetails(response.statusCode, erpError.code);
        }
        return response;
    }

    private HttpRequest buildRequest(String method, String path, String body, Map<String, String> extraHeaders) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint(CALLOUT_PREFIX + company.NamedCredential__c + normalizePath(path));
        request.setMethod(method);
        request.setTimeout(IntegrationSettings.timeoutMs());
        request.setHeader(HEADER_ACCEPT, JSON_CONTENT_TYPE);
        request.setHeader(HEADER_COMPANY, company.CompanyCode__c);
        request.setHeader(HEADER_CORRELATION, IntegrationLogger.getCorrelationId());
        if (body != null) {
            request.setHeader(HEADER_CONTENT_TYPE, JSON_CONTENT_TYPE);
            request.setBody(body);
        }
        if (extraHeaders != null) {
            for (String headerName : extraHeaders.keySet()) {
                request.setHeader(headerName, extraHeaders.get(headerName));
            }
        }
        return request;
    }

    private IntegrationLogger.CalloutEntry newLogEntry(HttpRequest request, String operation, Id relatedRecordId) {
        IntegrationLogger.CalloutEntry entry = new IntegrationLogger.CalloutEntry();
        entry.source = SOURCE;
        entry.operation = operation;
        entry.companyCode = company.CompanyCode__c;
        entry.httpMethod = request.getMethod();
        entry.endpoint = request.getEndpoint();
        entry.requestBody = request.getBody();
        entry.relatedRecordId = relatedRecordId;
        return entry;
    }

    private static String normalizePath(String path) {
        if (String.isBlank(path)) {
            throw new AcmeErpException('ERP resource path is required.');
        }
        return path.startsWith('/') ? path : '/' + path;
    }

    private static Map<String, Object> parseEnvelope(String body) {
        if (String.isBlank(body)) {
            return new Map<String, Object>();
        }
        try {
            Object parsed = JSON.deserializeUntyped(body);
            return parsed instanceof Map<String, Object> ? (Map<String, Object>) parsed : new Map<String, Object>{ 'data' => parsed };
        } catch (JSONException parseError) {
            return new Map<String, Object>{ 'success' => false, 'errors' => new List<Object>{ new Map<String, Object>{ 'code' => 'INVALID_JSON', 'message' => 'Acme ERP returned a body that is not JSON.' } } };
        }
    }

    private static ErpError findError(Response response) {
        Boolean httpOk = response.statusCode >= 200 && response.statusCode < 300;
        Object successFlag = response.envelope.get('success');
        Boolean bodyOk = !(successFlag instanceof Boolean) || (Boolean) successFlag;
        if (httpOk && bodyOk) {
            return null;
        }
        ErpError erpError = firstError(response.envelope.get('errors'));
        if (erpError == null) {
            erpError = new ErpError();
            erpError.code = 'HTTP_' + response.statusCode;
            erpError.message = 'Acme ERP returned HTTP ' + response.statusCode + '.';
        }
        return erpError;
    }

    private static ErpError firstError(Object errors) {
        if (!(errors instanceof List<Object>) || ((List<Object>) errors).isEmpty()) {
            return null;
        }
        Object first = ((List<Object>) errors)[0];
        if (!(first instanceof Map<String, Object>)) {
            return null;
        }
        Map<String, Object> errorMap = (Map<String, Object>) first;
        ErpError erpError = new ErpError();
        erpError.code = String.valueOf(errorMap.get('code'));
        erpError.message = 'Acme ERP error ' + erpError.code + ': ' + String.valueOf(errorMap.get('message'));
        return erpError;
    }

    private class ErpError {
        String code;
        String message;
    }
}
