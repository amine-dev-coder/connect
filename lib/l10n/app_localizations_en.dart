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
  String get searchProductHint => 'Search by name, brand or ref';

  @override
  String get byCategory => 'By Category';

  @override
  String get byBrand => 'By Brand';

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
  String get total => 'Total';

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
  String get deleteAll => 'Delete All';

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
  String get todaysCash => 'Today\'s Revenue';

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
  String get previousDebt => 'Previous Debt';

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
  String get invalidAmount => 'Invalid Amount';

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
  String get amount => 'Amount';

  @override
  String get confirm => 'Confirm';

  @override
  String get supplier => 'Supplier';

  @override
  String get newPurchase => 'New Purchase';

  @override
  String priceChangedWarning(String old, String newPrice) {
    return 'Price changed! ($old -> $newPrice)';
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
  String createSupplier(String name) {
    return 'Create \'$name\'';
  }

  @override
  String itemsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Items',
      one: '1 Item',
      zero: 'No items',
    );
    return '$_temp0';
  }

  @override
  String get searchSupplier => 'Search Supplier';

  @override
  String lastPrice(String price) {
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

  @override
  String get paySupplier => 'Pay Supplier';

  @override
  String get searchForSupplier => 'Search for a supplier';

  @override
  String supplierNameLabel(Object name) {
    return 'Supplier: $name';
  }

  @override
  String currentSupplierDebt(Object amount) {
    return 'Current Debt: $amount';
  }

  @override
  String soldeCaisse(Object amount) {
    return 'Cashbox Balance: $amount';
  }

  @override
  String get insufficientCashbox => 'Insufficient cashbox balance';

  @override
  String supplierCreditWarning(Object amount) {
    return 'Warning: Overpayment will create credit of $amount';
  }

  @override
  String get discrepancyReason =>
      'Discrepancy Reason (Why is there a difference?)';

  @override
  String get confirmWithDifference => 'Confirm with Difference';

  @override
  String get lightMode => 'Light Mode';

  @override
  String get darkMode => 'Dark Mode';

  @override
  String get language => 'Language';

  @override
  String get connect => 'Connect';

  @override
  String get add => 'Add';

  @override
  String get cancel => 'Cancel';

  @override
  String get ok => 'OK';

  @override
  String get unknown => 'Unknown';

  @override
  String get closingCashRegister => 'Closing Cash Register';

  @override
  String get addExpense => 'Add Expense';

  @override
  String get expenseName => 'Expense Name (e.g., Fuel)';

  @override
  String get amountDzd => 'Amount (DZD)';

  @override
  String errorAddingExpense(Object error) {
    return 'Error adding expense: $error';
  }

  @override
  String get cashRegister => 'Cash Register';

  @override
  String get startYourDay => 'Start your day';

  @override
  String get currentBalance => 'Current Balance';

  @override
  String get actualCash => 'Actual Cash:';

  @override
  String get difference => 'Difference:';

  @override
  String reasonLabel(Object reason) {
    return 'Reason: $reason';
  }

  @override
  String get registerClosed => 'REGISTER CLOSED';

  @override
  String get inflow => 'In';

  @override
  String get outflow => 'Out';

  @override
  String get transactions => 'Transactions';

  @override
  String get closeRegisterLong => 'CLOSE REGISTER FOR TODAY';

  @override
  String get selectLanguage => 'Select Language';

  @override
  String get english => 'English';

  @override
  String get arabic => 'Arabic';

  @override
  String get french => 'French';

  @override
  String get todaySales => 'Today\'s Sales';

  @override
  String errorLoadingSales(Object error) {
    return 'Error: $error';
  }

  @override
  String get tapForDetails => 'Tap for details';

  @override
  String get unknownCustomer => 'Unknown Customer';

  @override
  String get unknownProduct => 'Unknown Product';

  @override
  String moreItems(Object count) {
    return ' $count more';
  }

  @override
  String get noItems => 'No items';

  @override
  String totalAmountDzd(Object amount) {
    return 'Total: $amount DZD';
  }

  @override
  String deliveryLabel(Object date) {
    return 'Delivery: $date';
  }

  @override
  String orderAcceptedMsg(Object date) {
    return 'Order accepted! Delivery: $date';
  }

  @override
  String acceptanceFailed(Object error) {
    return 'Acceptance failed: $error';
  }

  @override
  String get deliveryConfirmedMsg =>
      '✓ Delivery confirmed! Generating receipt...';

  @override
  String deliveryFailed(Object error) {
    return 'Delivery failed: $error';
  }

  @override
  String get noAuditLog => 'No audit log found for this order yet.';

  @override
  String get noOrdersMsg =>
      'No orders yet — you\'ll see new orders here instantly when customers place them';

  @override
  String get todaySalesTitle => 'Today\'s Sales';

  @override
  String get refresh => 'Refresh';

  @override
  String get noSalesToday => 'No sales today';

  @override
  String get totalRevenue => 'Total Revenue';

  @override
  String get vente => 'sale';

  @override
  String get ventes => 'sales';

  @override
  String get directSale => 'Direct Sale';

  @override
  String get customerInconnu => 'Unknown Client';

  @override
  String paye(Object amount) {
    return 'Paid: $amount';
  }

  @override
  String get reste => 'Remaining';

  @override
  String whatsappError(Object error) {
    return 'Could not open WhatsApp: $error';
  }

  @override
  String get productAlreadyInList => 'Product already in list';

  @override
  String get selectSupplierAndItems => 'Please select a supplier and add items';

  @override
  String get purchaseCompleted => 'Purchase Completed';

  @override
  String purchaseIdLabel(Object id) {
    return 'Purchase ID: $id';
  }

  @override
  String get supplierLabel => 'Supplier:';

  @override
  String totalPurchaseLabel(Object amount) {
    return 'Total: $amount';
  }

  @override
  String get costTrackingEnabled => 'Cost tracking enabled';

  @override
  String get inventoryUpdated => 'Inventory updated';

  @override
  String purchaseReceiptTitle(Object name) {
    return 'Purchase Receipt: $name';
  }

  @override
  String get qty => 'Qty';

  @override
  String get priceDa => 'Price (DA)';

  @override
  String get discPercent => 'Disc %';

  @override
  String get expectedBalance => 'Expected Balance';

  @override
  String get appliedDiscount => 'Applied Discount';

  @override
  String get totalBalance => 'Total Balance';

  @override
  String get paymentMade => 'Payment Made';

  @override
  String get newBalance => 'New Balance';

  @override
  String get footerText => 'Thank you for your business!';

  @override
  String get thankYou => 'Thank You';

  @override
  String get orderDetails => 'Order Details';

  @override
  String get unitPrice => 'Unit Price';

  @override
  String get archiveReceipt => 'Receipt Archive';

  @override
  String get syncStatus => 'Sync Status';

  @override
  String get startingSync => 'Starting Sync...';

  @override
  String get syncCycleComplete => 'Sync Cycle Complete';

  @override
  String get syncResetRetry => 'Sync state reset. Try syncing again.';

  @override
  String get syncQueueEmpty => 'Sync queue is empty';

  @override
  String get enterNewPassword => 'Please enter a new password';

  @override
  String get passwordUpdated => 'Password updated successfully!';

  @override
  String get resetPassword => 'Reset Password';

  @override
  String get otpSent => 'OTP sent successfully';

  @override
  String get insufficientFunds => 'Insufficient Funds';

  @override
  String get paymentRecordedSharing => 'Payment recorded. Sharing...';

  @override
  String get changeLanguage => 'Change Language';

  @override
  String get close => 'Close';

  @override
  String get home => 'Home';

  @override
  String errorLoadingHistory(Object error) {
    return 'Error loading history: $error';
  }

  @override
  String purchaseReceipt(String name) {
    return 'Purchase Receipt: $name';
  }

  @override
  String get dbErrorCostTracking =>
      'DB Error: Cost tracking missing. Run SQL setup.';

  @override
  String get discountPercentShort => 'Disc %';

  @override
  String get refreshData => 'Refresh data';

  @override
  String pendingOrdersMessage(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pending orders',
      one: '1 pending order',
      zero: 'no pending orders',
    );
    return 'You have $_temp0';
  }

  @override
  String get deleteArchive => 'Delete Archive';

  @override
  String get deleteScopePrompt => 'Delete one order or all orders?';

  @override
  String get singleOrder => 'Single Order';

  @override
  String get selectOrderToDelete => 'Select Order to Delete';

  @override
  String get chooseAction => 'Choose Action';

  @override
  String get downloadThenDelete => 'Download then Delete';

  @override
  String get deleteOnly => 'Delete Only';

  @override
  String get orderDeletedSuccess =>
      'Order permanently removed from local storage';

  @override
  String deleteOrdersCount(Object count) {
    return 'Delete $count orders';
  }

  @override
  String get batchDeletePrompt =>
      'Do you want to download receipts before deleting these orders from local archive?';

  @override
  String get localArchiveCleared => 'Local archive permanently cleared';

  @override
  String get selectAll => 'Select All';

  @override
  String get deleteSelected => 'Delete Selected';

  @override
  String get enterSelectionMode => 'Enter Selection Mode';

  @override
  String get expectedOn => 'Expected on';

  @override
  String get products => 'Products';

  @override
  String get viewReceiptPdf => 'View Receipt (PDF)';

  @override
  String get customer => 'Customer';

  @override
  String acceptedExpected(Object date) {
    return 'Accepted - Expected: $date';
  }

  @override
  String get client => 'Client';

  @override
  String get clientLabel => 'Client:';

  @override
  String get telLabel => 'Tel:';

  @override
  String get addressLabel => 'Address:';

  @override
  String get totalPurchase => 'Total Purchase';

  @override
  String get paymentReceipt => 'Payment Receipt';

  @override
  String get purchaseInvoice => 'Purchase Invoice';

  @override
  String get salesInvoice => 'Sales Invoice';

  @override
  String get paymentMethod => 'Payment Method';

  @override
  String get cash => 'Cash';

  @override
  String get bankTransfer => 'Bank Transfer';

  @override
  String get check => 'Check';

  @override
  String get other => 'Other';

  @override
  String get addMoney => 'Add Money';

  @override
  String get entryReason => 'Entry Reason (e.g., Found Money)';

  @override
  String get transferBtn => 'Transfer';

  @override
  String get transferMoney => 'Transfer Money';

  @override
  String get transferBetweenRegisters => 'Transfer Between Registers';

  @override
  String get currentRegister => 'Current Register';

  @override
  String get selectTargetRegister => 'Select Target Register';

  @override
  String get amountToTransfer => 'Amount to Transfer';

  @override
  String get confirmTransfer => 'Confirm Transfer';

  @override
  String get transferCompleted => 'Transfer completed successfully!';

  @override
  String get insufficientBalance => 'Insufficient balance';

  @override
  String get selectRegisterFirst => 'Select target register first';

  @override
  String get transferOut => 'Transfer Out';

  @override
  String get transferIn => 'Transfer In';

  @override
  String transferTo(String name) {
    return 'Transfer to $name';
  }

  @override
  String transferFrom(String name) {
    return 'Transfer from $name';
  }

  @override
  String get totalExpenses => 'Total Expenses';

  @override
  String get expenseDetails => 'Expense Details';

  @override
  String get thisWeek => 'This Week';

  @override
  String get thisMonth => 'This Month';

  @override
  String get allPeriods => 'All';

  @override
  String get today => 'Today';

  @override
  String get noExpensesRecorded => 'No expenses recorded in this period';

  @override
  String get salesVolume => 'Sales Volume';

  @override
  String get totalPurchases => 'Total Purchases';

  @override
  String get fifoProfit => 'Profit (FIFO)';

  @override
  String get salesDetails => 'Sales Details';

  @override
  String get purchaseDetails => 'Purchase Details';

  @override
  String get noSalesRecorded => 'No sales recorded for this period';

  @override
  String get noPurchasesRecorded => 'No purchases recorded for this period';

  @override
  String get liquidity => 'Total Liquidity';

  @override
  String get myRegister => 'My Register';

  @override
  String get scanQrCode => 'Scan QR Code';

  @override
  String get noProductFoundForCode => 'No product found for this code';

  @override
  String get addToCart => 'Add to Cart';

  @override
  String get scanAnother => 'Scan Another';

  @override
  String get flashlight => 'Flashlight';

  @override
  String get editProduct => 'Edit Product';

  @override
  String get productNameLabel => 'Product Name *';

  @override
  String get retailSellingPriceLabel => 'Retail Selling Price (Per Unit) *';

  @override
  String get wholesaleSellingPriceLabel =>
      'Wholesale Selling Price (Per Carton) *';

  @override
  String get piecesPerCartonLabel => 'Pieces Per Carton *';

  @override
  String get categoryOptional => 'Category (Optional)';

  @override
  String get referenceOptional => 'Reference (Optional)';

  @override
  String get buyingPriceOptional => 'Buying Price (Optional)';

  @override
  String get initialStockOptional => 'Initial Stock Quantity (Optional)';

  @override
  String get barcodeOptional => 'Barcode / SKU (Optional)';

  @override
  String get brandOptional => 'Brand (Optional)';

  @override
  String get updateProduct => 'Update Product';

  @override
  String get saveProduct => 'Save Product';

  @override
  String get supplierDebts => 'Supplier Debts';

  @override
  String get customerDebts => 'Customer Debts';

  @override
  String get highestDebt => 'Highest Debt';

  @override
  String get lowestDebt => 'Lowest Debt';

  @override
  String get nameAZ => 'Name (A-Z)';

  @override
  String get searchCustomers => 'Search customers...';

  @override
  String get searchSuppliers => 'Search suppliers...';

  @override
  String get noCustomersWithDebt => 'No customers with outstanding debts';

  @override
  String get noSuppliersWithDebt => 'No suppliers with outstanding debts';

  @override
  String get myTargets => 'My Targets';

  @override
  String get targetsAndProgress => 'Targets & Progress';

  @override
  String get monthlyRevenueTarget => 'Monthly Revenue Goal';

  @override
  String get monthlyCollectionsTarget => 'Monthly Collections Goal';

  @override
  String get dailyPaceTarget => 'Recommended Daily Pace';

  @override
  String get todayProgress => 'Today';

  @override
  String get pendingSyncLabel => 'Pending sync';

  @override
  String get offlineCachedLabel => 'Offline (cached data)';

  @override
  String get activeChallenge => 'Active Challenge';

  @override
  String get aheadOfPace => 'On track';

  @override
  String get behindPace => 'Behind pace';

  @override
  String get remainingToGoal => 'Remaining to goal';

  @override
  String daysRemainingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days left',
      one: '1 day left',
    );
    return '$_temp0';
  }

  @override
  String get noTargetsAssignedYet =>
      'No active targets have been assigned yet by management.';

  @override
  String get annualBreakdown => 'Annual Breakdown';

  @override
  String get todaysCollections => 'Today\'s Collections';

  @override
  String get stockAndInventory => 'Stock & Inventory';

  @override
  String get registerOpenLabel => 'Open';

  @override
  String get registerClosedLabel => 'Closed today';

  @override
  String get goalAchievedLabel => 'Goal Achieved';

  @override
  String get surplusLabel => 'Surplus';

  @override
  String get collectionRemindersToday => 'Today\'s Collection Reminders';

  @override
  String get unassignedLabel => 'Unassigned';

  @override
  String get mineOrdersFilter => 'Mine';

  @override
  String get allOrdersFilter => 'All';

  @override
  String get tapToViewOrders => 'Tap to view orders';

  @override
  String get activeShiftLabel => 'Shift Active';

  @override
  String get closedShiftLabel => 'Shift Closed';

  @override
  String stockAvailableCount(String count) {
    return 'Stock: $count';
  }

  @override
  String get stockOutOfStock => 'Out of Stock';

  @override
  String get stockLowLabel => 'Low Stock';

  @override
  String get stockInStockLabel => 'In Stock';

  @override
  String stockExceedsWarning(String count) {
    return 'Exceeds stock ($count short)';
  }

  @override
  String get turnoverSubtitle => 'Invoices & orders';

  @override
  String get zeroBalanceHint => 'No activity yet';

  @override
  String get debtSettledPill => 'Settled';

  @override
  String get debtDuePill => 'Due';

  @override
  String get debtZeroHint => 'Balance settled';

  @override
  String get statusConfirmed => 'Confirmed';

  @override
  String get statusDelivering => 'Delivering';

  @override
  String get statusCancelled => 'Cancelled';

  @override
  String get driverAssigned => 'Driver assigned';

  @override
  String get detailsPill => 'Ledger';
}
