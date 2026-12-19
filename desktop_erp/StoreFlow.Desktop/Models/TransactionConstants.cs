namespace StoreFlow.Desktop.Models
{
    public static class TransactionCategory
    {
        public const string Sale = "sale";
        public const string Purchase = "purchase";
        public const string SaleReturn = "sale_return";
        public const string PurchaseReturn = "purchase_return";
        public const string CustomerPayment = "customer_payment";
        public const string SupplierPayment = "supplier_payment";
    }

    public static class TransactionStatus
    {
        public const string Pending = "pending";
        public const string Completed = "completed";
        public const string Cancelled = "cancelled";
    }
}
