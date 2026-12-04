/**
 * Raised when a call to the Acme ERP fails, either at HTTP level (timeout, 4xx, 5xx)
 * or because the ERP answered HTTP 2xx but reported a business error in the body.
 * Also used for configuration problems found before any callout is made.
 */
public class AcmeErpException extends Exception {
    /** HTTP status returned by the ERP, or null when no response was received. */
    public Integer statusCode { get; private set; }

    /** Business error code from the ERP error envelope, for example CUSTOMER_BLOCKED. */
    public String erpErrorCode { get; private set; }

    /**
     * Attaches the HTTP status and ERP error code to the exception.
     * @param statusCode HTTP status code, may be null
     * @param erpErrorCode ERP business error code, may be null
     * @return this exception, so it can be thrown in one statement
     * @example
     * throw new AcmeErpException('Customer is blocked').withDetails(200, 'CUSTOMER_BLOCKED');
     */
    public AcmeErpException withDetails(Integer statusCode, String erpErrorCode) {
        this.statusCode = statusCode;
        this.erpErrorCode = erpErrorCode;
        return this;
    }
}
