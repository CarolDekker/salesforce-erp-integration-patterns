/**
 * Routing HttpCalloutMock for the Acme ERP. Routes match on HTTP method and on the
 * longest path prefix (query string included), so one mock can serve a whole flow:
 * simulate, credit check and order creation in the same test.
 * Requests are recorded for assertions on endpoint, headers and body.
 */
@IsTest
public class AcmeErpMock implements HttpCalloutMock {
    private final List<Route> routes = new List<Route>();
    private Boolean unreachable = false;

    /** Every request received, in order. */
    public final List<HttpRequest> requests = new List<HttpRequest>();

    private class Route {
        String method;
        String pathPrefix;
        Integer statusCode;
        String body;
    }

    /**
     * Adds a route.
     * @param method HTTP method
     * @param pathPrefix path after the Named Credential, for example /orders/simulate
     * @param statusCode HTTP status to return
     * @param body response body
     * @return this mock, for chaining
     */
    public AcmeErpMock addRoute(String method, String pathPrefix, Integer statusCode, String body) {
        Route route = new Route();
        route.method = method;
        route.pathPrefix = pathPrefix;
        route.statusCode = statusCode;
        route.body = body;
        routes.add(route);
        return this;
    }

    /**
     * Makes every request fail as if the ERP did not answer.
     * @return this mock
     */
    public AcmeErpMock simulateTimeout() {
        unreachable = true;
        return this;
    }

    /**
     * @param request outgoing request
     * @return the response of the best matching route, or 404 with an ERP error envelope
     */
    public HttpResponse respond(HttpRequest request) {
        requests.add(request);
        if (unreachable) {
            throw new CalloutException('Read timed out');
        }
        String path = pathOf(request.getEndpoint());
        Route match;
        for (Route route : routes) {
            Boolean fits = route.method == request.getMethod() && path.startsWith(route.pathPrefix);
            if (fits && (match == null || route.pathPrefix.length() > match.pathPrefix.length())) {
                match = route;
            }
        }
        HttpResponse response = new HttpResponse();
        response.setHeader('Content-Type', 'application/json');
        response.setStatusCode(match?.statusCode ?? 404);
        response.setBody(match?.body ?? failure('NOT_FOUND', 'No mock route for ' + request.getMethod() + ' ' + path));
        return response;
    }

    /**
     * @param method HTTP method
     * @param pathPrefix path prefix
     * @return number of recorded requests that match
     */
    public Integer countRequests(String method, String pathPrefix) {
        return findRequests(method, pathPrefix).size();
    }

    /**
     * @param method HTTP method
     * @param pathPrefix path prefix
     * @return the last matching request, or null
     */
    public HttpRequest lastRequest(String method, String pathPrefix) {
        List<HttpRequest> matches = findRequests(method, pathPrefix);
        return matches.isEmpty() ? null : matches[matches.size() - 1];
    }

    private List<HttpRequest> findRequests(String method, String pathPrefix) {
        List<HttpRequest> matches = new List<HttpRequest>();
        for (HttpRequest request : requests) {
            if (request.getMethod() == method && pathOf(request.getEndpoint()).startsWith(pathPrefix)) {
                matches.add(request);
            }
        }
        return matches;
    }

    private static String pathOf(String endpoint) {
        String withoutPrefix = endpoint.removeStart('callout:');
        Integer slash = withoutPrefix.indexOf('/');
        return slash < 0 ? '/' : withoutPrefix.substring(slash);
    }

    // ------------------------------------------------------------------ payload builders

    /** @return success envelope around data */
    public static String ok(Object data) {
        return JSON.serialize(new Map<String, Object>{ 'success' => true, 'data' => data, 'errors' => new List<Object>() });
    }

    /** @return success envelope with paging meta */
    public static String page(Object data, Integer pageNumber, Integer totalPages) {
        Map<String, Object> meta = new Map<String, Object>{ 'page' => pageNumber, 'totalPages' => totalPages, 'hasMore' => pageNumber < totalPages };
        return JSON.serialize(new Map<String, Object>{ 'success' => true, 'data' => data, 'errors' => new List<Object>(), 'meta' => meta });
    }

    /** @return error envelope with one error */
    public static String failure(String code, String message) {
        return JSON.serialize(
            new Map<String, Object>{ 'success' => false, 'data' => null, 'errors' => new List<Object>{ new Map<String, Object>{ 'code' => code, 'message' => message } } }
        );
    }

    /** @return data block of GET /customers/{code}/credit */
    public static Map<String, Object> credit(Decimal creditLimit, Decimal usedAmount, Integer maxOverdueDays) {
        return new Map<String, Object>{
            'customerCode' => TestDataFactory.CUSTOMER_CODE,
            'creditLimit' => creditLimit,
            'usedAmount' => usedAmount,
            'overdueAmount' => maxOverdueDays > 0 ? 50 : 0,
            'maxOverdueDays' => maxOverdueDays
        };
    }

    /** @return data block of POST /orders/simulate */
    public static Map<String, Object> simulation(Decimal itemsTotal, Decimal taxTotal, Decimal freightAmount) {
        return new Map<String, Object>{
            'itemsTotal' => itemsTotal,
            'taxTotal' => taxTotal,
            'freightAmount' => freightAmount,
            'grandTotal' => itemsTotal + taxTotal + freightAmount,
            'lines' => new List<Object>{
                new Map<String, Object>{ 'productCode' => 'P-0', 'quantity' => 1, 'unitPrice' => itemsTotal, 'taxAmount' => taxTotal, 'lineTotal' => itemsTotal + taxTotal }
            }
        };
    }

    /** @return data block of POST /orders and GET /orders/{number} */
    public static Map<String, Object> erpOrder(String orderNumber, String status, Decimal totalAmount) {
        return new Map<String, Object>{ 'orderNumber' => orderNumber, 'status' => status, 'totalAmount' => totalAmount, 'message' => 'Status ' + status };
    }

    /** @return one row of GET /sales-targets */
    public static Map<String, Object> targetRow(String key, Decimal targetAmount) {
        return new Map<String, Object>{ 'key' => key, 'salesRepCode' => 'R01', 'productLine' => 'Line A', 'targetAmount' => targetAmount, 'achievedAmount' => 0 };
    }
}
