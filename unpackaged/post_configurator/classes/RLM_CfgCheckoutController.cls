/**
 * Apex behind the checkout step of rlmProductConfigurator and the rlmOrderThankYou page. A thin wrapper: the
 * work, and the security reasoning, are in RLM_CfgCheckoutService.
 */
public with sharing class RLM_CfgCheckoutController {
    @AuraEnabled
    public static void prepareCustomer(String cartId, String cartToken, Map<String, String> contact) {
        try {
            RLM_CfgCheckoutService.prepareCustomer(cartId, cartToken, contact);
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            throw fail(e.getMessage());
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'prepareCustomer: ' + e.getMessage() + ' ' + e.getStackTraceString());
            throw fail('We could not save your details. Please try again in a moment.');
        }
    }

    @AuraEnabled
    public static RLM_CfgCheckoutService.Confirmation placeOrder(String cartId, String cartToken) {
        try {
            return RLM_CfgCheckoutService.placeOrder(cartId, cartToken);
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            throw fail(e.getMessage());
        } catch (Exception e) {
            // Not written for customers: log it, show a plain message.
            System.debug(LoggingLevel.ERROR, 'placeOrder: ' + e.getMessage() + ' ' + e.getStackTraceString());
            throw fail('We could not place your order. Please try again in a moment.');
        }
    }

    @AuraEnabled
    public static RLM_CfgCheckoutService.Confirmation getConfirmation(String token) {
        try {
            return RLM_CfgCheckoutService.getConfirmation(token);
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            throw fail(e.getMessage());
        }
    }

    private static AuraHandledException fail(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
