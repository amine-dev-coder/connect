// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'StoreFlow';

  @override
  String get categories => 'Categories';

  @override
  String get selectCategory => 'Select Category';

  @override
  String get loading => 'Loading...';

  @override
  String get error => 'Error';

  @override
  String get retry => 'Retry';

  @override
  String get noCategories => 'No categories available';

  @override
  String get login => 'Login';

  @override
  String get email => 'Email';

  @override
  String get password => 'Password';

  @override
  String get logout => 'Logout';

  @override
  String get errorLoadingCategories => 'Failed to load categories';

  @override
  String get searchProduct => 'Search product...';

  @override
  String get noProducts => 'No products found';

  @override
  String coulissage(Object count) {
    return 'Coulissage: $count';
  }

  @override
  String retailPrice(Object price) {
    return 'Retail Price: $price';
  }

  @override
  String wholesalePrice(Object price) {
    return 'Wholesale Price: $price';
  }

  @override
  String get quantity => 'Quantity';

  @override
  String bestPriceAlert(Object count) {
    return 'Best: buy $count+ for a better price!';
  }

  @override
  String get total => 'TOTAL:';

  @override
  String get cart => 'Cart';

  @override
  String get clearCart => 'Clear Cart';

  @override
  String get clearCartConfirm => 'Are you sure you want to remove all items?';

  @override
  String get no => 'NO';

  @override
  String get yes => 'YES';

  @override
  String get cartEmpty => 'Your cart is empty';

  @override
  String cartonUnitFormat(Object cartons, Object units) {
    return '$cartons Carton + $units Piece';
  }

  @override
  String get confirmOrder => 'Confirm Order';

  @override
  String get whatsappGreeting => 'Hello, I have a new order:\n\n';

  @override
  String whatsappQuantity(Object qty) {
    return '  Quantity: $qty\n';
  }

  @override
  String whatsappPrice(Object price) {
    return '  Price: $price\n\n';
  }

  @override
  String whatsappTotal(Object total) {
    return 'Total Amount: $total DA\n';
  }

  @override
  String get whatsappThanks => 'Thank you!';

  @override
  String get signup => 'Sign Up';

  @override
  String get signupSuccess =>
      'Account created! Check your email to confirm registration.';

  @override
  String get newAccount => 'Create New Account';

  @override
  String get forgotPassword => 'Forgot Password?';

  @override
  String get resetEmailSent => 'Password reset email sent!';

  @override
  String get enterEmail => 'Please enter your email';

  @override
  String get fullName => 'Full Name';

  @override
  String get confirmPassword => 'Confirm Password';

  @override
  String get whatsappNumber => 'WhatsApp Number';

  @override
  String get passwordsDoNotMatch => 'Passwords do not match';

  @override
  String get registrationSuccess => 'Registration successful! Please login.';

  @override
  String get customerDashboard => 'Customer Dashboard';

  @override
  String get driverDashboard => 'Seller Dashboard';

  @override
  String get adminDashboard => 'Admin Dashboard';

  @override
  String get totalSpent => 'Total Amount Spent';

  @override
  String get debt => 'Debt';

  @override
  String get personalInformation => 'Personal Information';

  @override
  String get currentOrders => 'Current Orders';

  @override
  String get goToProducts => 'Go to Products';

  @override
  String get contactUs => 'Contact Us';

  @override
  String get orderId => 'Order ID';

  @override
  String get status => 'Status';

  @override
  String get pending => 'Pending';

  @override
  String get shipped => 'Shipped';

  @override
  String get delivered => 'Delivered';

  @override
  String get cancelled => 'Cancelled';

  @override
  String get assignedOrders => 'Assigned Orders';

  @override
  String get confirmDelivery => 'Confirm Delivery';

  @override
  String get paidAmount => 'Paid Amount';

  @override
  String get location => 'Location (City/Address)';

  @override
  String get address => 'Address';

  @override
  String get contactStore => 'Contact Store WhatsApp';

  @override
  String get save => 'Save';

  @override
  String get deliveryDate => 'Delivery Date';

  @override
  String get customersList => 'Customers List';

  @override
  String get assignDriver => 'Assign Seller';

  @override
  String get editData => 'Edit Data';

  @override
  String get currency => 'DA';

  @override
  String get lastOrder => 'Last Order';

  @override
  String get todaysCash => 'Today\'s Cash';

  @override
  String get toDeliver => 'To Deliver';

  @override
  String get paidInFull => 'Paid in Full';

  @override
  String get paidInFullSubtitle => 'Paid in Full';

  @override
  String get paidNothing => 'Paid Nothing';

  @override
  String get paidNothingSubtitle => 'Paid Nothing';

  @override
  String get viewDeliveryArchive => 'View Delivery Archive';

  @override
  String warningRole(Object role) {
    return 'Warning: Your account role is \"$role\". You must be a \"seller\" to see and accept new orders.';
  }

  @override
  String get noAssignedOrders => 'No assigned orders';

  @override
  String get newDirectSale => 'New Direct Sale';

  @override
  String get completeSale => 'Complete Sale';

  @override
  String get walkInCustomer => 'Walk-in Customer';

  @override
  String get enterCustomerDetails => 'Enter Customer Details (Optional)';

  @override
  String get allOrders => 'All Orders';

  @override
  String get name => 'Name';

  @override
  String get phone => 'Phone';

  @override
  String get acceptOrderTitle => 'Accept Order?';

  @override
  String get newOrderAmount => 'New Order Amount:';

  @override
  String get previousDebt => 'Previous Debt:';

  @override
  String get totalDue => 'Total Due';

  @override
  String get confirmAcceptance => 'Confirm Acceptance';

  @override
  String get discountAmount => 'Discount Amount';

  @override
  String get netToPay => 'Net to Pay:';

  @override
  String get payDebtOnly => 'Pay Debt Only';

  @override
  String get searchCustomerDebt => 'Search for a customer with debt';

  @override
  String customerName(Object name) {
    return 'Customer: $name';
  }

  @override
  String currentDebt(Object amount) {
    return 'Current Debt: $amount';
  }

  @override
  String amountReceived(Object currency) {
    return 'Amount Received ($currency)';
  }

  @override
  String get confirmAndPrint => 'Confirm & Print';

  @override
  String get viewAndAccept => 'View & Accept';

  @override
  String get noCustomerLinked => 'No customer linked';

  @override
  String get invalidAmount => 'Invalid amount';

  @override
  String get discount => 'Discount';

  @override
  String get noArchivedDeliveries => 'No archived deliveries found.';

  @override
  String get collected => 'Collected';

  @override
  String deliveredOn(Object date) {
    return 'Delivered: $date';
  }

  @override
  String get deliveryArchive => 'Delivery Archive';

  @override
  String get debtorsList => 'Debtors List';

  @override
  String get noDebtorsFound => 'No debtors found.';

  @override
  String get noActiveOrders => 'No active orders';

  @override
  String get openingBalance => 'Opening Balance';

  @override
  String get amount => 'Amount';

  @override
  String get confirm => 'Confirm';

  @override
  String get initialCashPrompt =>
      'Please enter the cash amount taken from the store this morning.';

  @override
  String get foodAllowanceDeduction =>
      '* A 250 DZD deduction will be applied for food expenses.';

  @override
  String get supplier => 'Supplier';

  @override
  String get newPurchase => 'New Purchase';

  @override
  String priceChangedWarning(Object newPrice, Object oldPrice) {
    return 'Price changed from $oldPrice to $newPrice. Intentional?';
  }

  @override
  String get addNewProduct => 'Add New Product';

  @override
  String get confirmPurchase => 'Confirm Purchase';

  @override
  String get purchaseSaved => 'Purchase saved successfully!';

  @override
  String get selectSupplier => 'Select Supplier';

  @override
  String createSupplier(Object name) {
    return 'Create new supplier: $name';
  }

  @override
  String itemsCount(Object count) {
    return '$count items';
  }

  @override
  String get searchSupplier => 'Search Supplier';

  @override
  String lastPrice(Object price) {
    return 'Last: $price';
  }

  @override
  String get orderDate => 'Order Date';

  @override
  String get cancelOrder => 'Cancel Order';

  @override
  String get cancelOrderConfirm =>
      'Are you sure you want to cancel this order?';

  @override
  String get previewReceipt => 'Preview Receipt';

  @override
  String get purchasePreview => 'Purchase Preview';

  @override
  String get amountPaid => 'Amount Paid';

  @override
  String get confirmAndPay => 'Confirm Payment & Receive Stock';

  @override
  String cashRegisterDeductionWarning(Object amount) {
    return 'Note: $amount will be deducted from your cash register.';
  }

  @override
  String get items => 'Items';

  @override
  String get balanceMismatch =>
      'Balances must match exactly. Please correct entries.';

  @override
  String get seller => 'Seller';

  @override
  String get editOrder => 'Edit Order';

  @override
  String get addItem => 'Add Item';

  @override
  String get saveChanges => 'Save Changes';

  @override
  String get orderUpdated => 'Order updated successfully';

  @override
  String get modifyOrder => 'Modify Order';

  @override
  String get phoneNumber => 'Phone Number';

  @override
  String get otp => 'OTP';

  @override
  String get sendOtp => 'Send OTP';

  @override
  String get invalidPhone => 'Invalid Algerian format (+213...)';

  @override
  String get switchToEmail => 'Use Email Login';

  @override
  String get switchToPhone => 'Use Phone Login';

  @override
  String get verifyAndLogin => 'Verify & Login';
}
