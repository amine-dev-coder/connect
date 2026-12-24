import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ar.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fr.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ar'),
    Locale('en'),
    Locale('fr'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'StoreFlow'**
  String get appTitle;

  /// No description provided for @categories.
  ///
  /// In en, this message translates to:
  /// **'Categories'**
  String get categories;

  /// No description provided for @selectCategory.
  ///
  /// In en, this message translates to:
  /// **'Select Category'**
  String get selectCategory;

  /// No description provided for @loading.
  ///
  /// In en, this message translates to:
  /// **'Loading...'**
  String get loading;

  /// No description provided for @error.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get error;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @noCategories.
  ///
  /// In en, this message translates to:
  /// **'No categories available'**
  String get noCategories;

  /// No description provided for @login.
  ///
  /// In en, this message translates to:
  /// **'Login'**
  String get login;

  /// No description provided for @email.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get email;

  /// No description provided for @password.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get password;

  /// No description provided for @logout.
  ///
  /// In en, this message translates to:
  /// **'Logout'**
  String get logout;

  /// No description provided for @errorLoadingCategories.
  ///
  /// In en, this message translates to:
  /// **'Failed to load categories'**
  String get errorLoadingCategories;

  /// No description provided for @searchProduct.
  ///
  /// In en, this message translates to:
  /// **'Search product...'**
  String get searchProduct;

  /// No description provided for @searchProductHint.
  ///
  /// In en, this message translates to:
  /// **'Search by name, brand or ref'**
  String get searchProductHint;

  /// No description provided for @byCategory.
  ///
  /// In en, this message translates to:
  /// **'By Category'**
  String get byCategory;

  /// No description provided for @byBrand.
  ///
  /// In en, this message translates to:
  /// **'By Brand'**
  String get byBrand;

  /// No description provided for @noProducts.
  ///
  /// In en, this message translates to:
  /// **'No products found'**
  String get noProducts;

  /// No description provided for @coulissage.
  ///
  /// In en, this message translates to:
  /// **'Coulissage: {count}'**
  String coulissage(Object count);

  /// No description provided for @retailPrice.
  ///
  /// In en, this message translates to:
  /// **'Retail Price: {price}'**
  String retailPrice(Object price);

  /// No description provided for @wholesalePrice.
  ///
  /// In en, this message translates to:
  /// **'Wholesale Price: {price}'**
  String wholesalePrice(Object price);

  /// No description provided for @quantity.
  ///
  /// In en, this message translates to:
  /// **'Quantity'**
  String get quantity;

  /// No description provided for @bestPriceAlert.
  ///
  /// In en, this message translates to:
  /// **'Best: buy {count}+ for a better price!'**
  String bestPriceAlert(Object count);

  /// No description provided for @total.
  ///
  /// In en, this message translates to:
  /// **'Total'**
  String get total;

  /// No description provided for @cart.
  ///
  /// In en, this message translates to:
  /// **'Cart'**
  String get cart;

  /// No description provided for @clearCart.
  ///
  /// In en, this message translates to:
  /// **'Clear Cart'**
  String get clearCart;

  /// No description provided for @clearCartConfirm.
  ///
  /// In en, this message translates to:
  /// **'Are you sure you want to remove all items?'**
  String get clearCartConfirm;

  /// No description provided for @no.
  ///
  /// In en, this message translates to:
  /// **'NO'**
  String get no;

  /// No description provided for @yes.
  ///
  /// In en, this message translates to:
  /// **'YES'**
  String get yes;

  /// No description provided for @cartEmpty.
  ///
  /// In en, this message translates to:
  /// **'Your cart is empty'**
  String get cartEmpty;

  /// No description provided for @cartonUnitFormat.
  ///
  /// In en, this message translates to:
  /// **'{cartons} Carton + {units} Piece'**
  String cartonUnitFormat(Object cartons, Object units);

  /// No description provided for @confirmOrder.
  ///
  /// In en, this message translates to:
  /// **'Confirm Order'**
  String get confirmOrder;

  /// No description provided for @whatsappGreeting.
  ///
  /// In en, this message translates to:
  /// **'Hello, I have a new order:\n\n'**
  String get whatsappGreeting;

  /// No description provided for @whatsappQuantity.
  ///
  /// In en, this message translates to:
  /// **'  Quantity: {qty}\n'**
  String whatsappQuantity(Object qty);

  /// No description provided for @whatsappPrice.
  ///
  /// In en, this message translates to:
  /// **'  Price: {price}\n\n'**
  String whatsappPrice(Object price);

  /// No description provided for @whatsappTotal.
  ///
  /// In en, this message translates to:
  /// **'Total Amount: {total} DA\n'**
  String whatsappTotal(Object total);

  /// No description provided for @whatsappThanks.
  ///
  /// In en, this message translates to:
  /// **'Thank you!'**
  String get whatsappThanks;

  /// No description provided for @signup.
  ///
  /// In en, this message translates to:
  /// **'Sign Up'**
  String get signup;

  /// No description provided for @signupSuccess.
  ///
  /// In en, this message translates to:
  /// **'Account created! Check your email to confirm registration.'**
  String get signupSuccess;

  /// No description provided for @newAccount.
  ///
  /// In en, this message translates to:
  /// **'Create New Account'**
  String get newAccount;

  /// No description provided for @forgotPassword.
  ///
  /// In en, this message translates to:
  /// **'Forgot Password?'**
  String get forgotPassword;

  /// No description provided for @resetEmailSent.
  ///
  /// In en, this message translates to:
  /// **'Password reset email sent!'**
  String get resetEmailSent;

  /// No description provided for @enterEmail.
  ///
  /// In en, this message translates to:
  /// **'Please enter your email'**
  String get enterEmail;

  /// No description provided for @fullName.
  ///
  /// In en, this message translates to:
  /// **'Full Name'**
  String get fullName;

  /// No description provided for @confirmPassword.
  ///
  /// In en, this message translates to:
  /// **'Confirm Password'**
  String get confirmPassword;

  /// No description provided for @whatsappNumber.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp Number'**
  String get whatsappNumber;

  /// No description provided for @passwordsDoNotMatch.
  ///
  /// In en, this message translates to:
  /// **'Passwords do not match'**
  String get passwordsDoNotMatch;

  /// No description provided for @registrationSuccess.
  ///
  /// In en, this message translates to:
  /// **'Registration successful! Please login.'**
  String get registrationSuccess;

  /// No description provided for @customerDashboard.
  ///
  /// In en, this message translates to:
  /// **'Customer Dashboard'**
  String get customerDashboard;

  /// No description provided for @driverDashboard.
  ///
  /// In en, this message translates to:
  /// **'Seller Dashboard'**
  String get driverDashboard;

  /// No description provided for @adminDashboard.
  ///
  /// In en, this message translates to:
  /// **'Admin Dashboard'**
  String get adminDashboard;

  /// No description provided for @totalSpent.
  ///
  /// In en, this message translates to:
  /// **'Total Amount Spent'**
  String get totalSpent;

  /// No description provided for @debt.
  ///
  /// In en, this message translates to:
  /// **'Debt'**
  String get debt;

  /// No description provided for @personalInformation.
  ///
  /// In en, this message translates to:
  /// **'Personal Information'**
  String get personalInformation;

  /// No description provided for @currentOrders.
  ///
  /// In en, this message translates to:
  /// **'Current Orders'**
  String get currentOrders;

  /// No description provided for @goToProducts.
  ///
  /// In en, this message translates to:
  /// **'Go to Products'**
  String get goToProducts;

  /// No description provided for @contactUs.
  ///
  /// In en, this message translates to:
  /// **'Contact Us'**
  String get contactUs;

  /// No description provided for @orderId.
  ///
  /// In en, this message translates to:
  /// **'Order ID'**
  String get orderId;

  /// No description provided for @status.
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get status;

  /// No description provided for @pending.
  ///
  /// In en, this message translates to:
  /// **'Pending'**
  String get pending;

  /// No description provided for @shipped.
  ///
  /// In en, this message translates to:
  /// **'Shipped'**
  String get shipped;

  /// No description provided for @delivered.
  ///
  /// In en, this message translates to:
  /// **'Delivered'**
  String get delivered;

  /// No description provided for @cancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get cancelled;

  /// No description provided for @assignedOrders.
  ///
  /// In en, this message translates to:
  /// **'Assigned Orders'**
  String get assignedOrders;

  /// No description provided for @confirmDelivery.
  ///
  /// In en, this message translates to:
  /// **'Confirm Delivery'**
  String get confirmDelivery;

  /// No description provided for @deleteAll.
  ///
  /// In en, this message translates to:
  /// **'Delete All'**
  String get deleteAll;

  /// No description provided for @paidAmount.
  ///
  /// In en, this message translates to:
  /// **'Paid Amount'**
  String get paidAmount;

  /// No description provided for @location.
  ///
  /// In en, this message translates to:
  /// **'Location (City/Address)'**
  String get location;

  /// No description provided for @address.
  ///
  /// In en, this message translates to:
  /// **'Address'**
  String get address;

  /// No description provided for @contactStore.
  ///
  /// In en, this message translates to:
  /// **'Contact Store WhatsApp'**
  String get contactStore;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @deliveryDate.
  ///
  /// In en, this message translates to:
  /// **'Delivery Date'**
  String get deliveryDate;

  /// No description provided for @customersList.
  ///
  /// In en, this message translates to:
  /// **'Customers List'**
  String get customersList;

  /// No description provided for @assignDriver.
  ///
  /// In en, this message translates to:
  /// **'Assign Seller'**
  String get assignDriver;

  /// No description provided for @editData.
  ///
  /// In en, this message translates to:
  /// **'Edit Data'**
  String get editData;

  /// No description provided for @currency.
  ///
  /// In en, this message translates to:
  /// **'DA'**
  String get currency;

  /// No description provided for @lastOrder.
  ///
  /// In en, this message translates to:
  /// **'Last Order'**
  String get lastOrder;

  /// No description provided for @todaysCash.
  ///
  /// In en, this message translates to:
  /// **'Today\'s Revenue'**
  String get todaysCash;

  /// No description provided for @toDeliver.
  ///
  /// In en, this message translates to:
  /// **'To Deliver'**
  String get toDeliver;

  /// No description provided for @paidInFull.
  ///
  /// In en, this message translates to:
  /// **'Paid in Full'**
  String get paidInFull;

  /// No description provided for @paidInFullSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Paid in Full'**
  String get paidInFullSubtitle;

  /// No description provided for @paidNothing.
  ///
  /// In en, this message translates to:
  /// **'Paid Nothing'**
  String get paidNothing;

  /// No description provided for @paidNothingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Paid Nothing'**
  String get paidNothingSubtitle;

  /// No description provided for @viewDeliveryArchive.
  ///
  /// In en, this message translates to:
  /// **'View Delivery Archive'**
  String get viewDeliveryArchive;

  /// No description provided for @warningRole.
  ///
  /// In en, this message translates to:
  /// **'Warning: Your account role is \"{role}\". You must be a \"seller\" to see and accept new orders.'**
  String warningRole(Object role);

  /// No description provided for @noAssignedOrders.
  ///
  /// In en, this message translates to:
  /// **'No assigned orders'**
  String get noAssignedOrders;

  /// No description provided for @newDirectSale.
  ///
  /// In en, this message translates to:
  /// **'New Direct Sale'**
  String get newDirectSale;

  /// No description provided for @completeSale.
  ///
  /// In en, this message translates to:
  /// **'Complete Sale'**
  String get completeSale;

  /// No description provided for @walkInCustomer.
  ///
  /// In en, this message translates to:
  /// **'Walk-in Customer'**
  String get walkInCustomer;

  /// No description provided for @enterCustomerDetails.
  ///
  /// In en, this message translates to:
  /// **'Enter Customer Details (Optional)'**
  String get enterCustomerDetails;

  /// No description provided for @allOrders.
  ///
  /// In en, this message translates to:
  /// **'All Orders'**
  String get allOrders;

  /// No description provided for @name.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get name;

  /// No description provided for @phone.
  ///
  /// In en, this message translates to:
  /// **'Phone'**
  String get phone;

  /// No description provided for @acceptOrderTitle.
  ///
  /// In en, this message translates to:
  /// **'Accept Order?'**
  String get acceptOrderTitle;

  /// No description provided for @newOrderAmount.
  ///
  /// In en, this message translates to:
  /// **'New Order Amount:'**
  String get newOrderAmount;

  /// No description provided for @previousDebt.
  ///
  /// In en, this message translates to:
  /// **'Previous Debt'**
  String get previousDebt;

  /// No description provided for @totalDue.
  ///
  /// In en, this message translates to:
  /// **'Total Due'**
  String get totalDue;

  /// No description provided for @confirmAcceptance.
  ///
  /// In en, this message translates to:
  /// **'Confirm Acceptance'**
  String get confirmAcceptance;

  /// No description provided for @discountAmount.
  ///
  /// In en, this message translates to:
  /// **'Discount Amount'**
  String get discountAmount;

  /// No description provided for @netToPay.
  ///
  /// In en, this message translates to:
  /// **'Net to Pay:'**
  String get netToPay;

  /// No description provided for @payDebtOnly.
  ///
  /// In en, this message translates to:
  /// **'Pay Debt Only'**
  String get payDebtOnly;

  /// No description provided for @searchCustomerDebt.
  ///
  /// In en, this message translates to:
  /// **'Search for a customer with debt'**
  String get searchCustomerDebt;

  /// No description provided for @customerName.
  ///
  /// In en, this message translates to:
  /// **'Customer: {name}'**
  String customerName(Object name);

  /// No description provided for @currentDebt.
  ///
  /// In en, this message translates to:
  /// **'Current Debt: {amount}'**
  String currentDebt(Object amount);

  /// No description provided for @amountReceived.
  ///
  /// In en, this message translates to:
  /// **'Amount Received ({currency})'**
  String amountReceived(Object currency);

  /// No description provided for @confirmAndPrint.
  ///
  /// In en, this message translates to:
  /// **'Confirm & Print'**
  String get confirmAndPrint;

  /// No description provided for @viewAndAccept.
  ///
  /// In en, this message translates to:
  /// **'View & Accept'**
  String get viewAndAccept;

  /// No description provided for @noCustomerLinked.
  ///
  /// In en, this message translates to:
  /// **'No customer linked'**
  String get noCustomerLinked;

  /// No description provided for @invalidAmount.
  ///
  /// In en, this message translates to:
  /// **'Invalid Amount'**
  String get invalidAmount;

  /// No description provided for @discount.
  ///
  /// In en, this message translates to:
  /// **'Discount'**
  String get discount;

  /// No description provided for @noArchivedDeliveries.
  ///
  /// In en, this message translates to:
  /// **'No archived deliveries found.'**
  String get noArchivedDeliveries;

  /// No description provided for @collected.
  ///
  /// In en, this message translates to:
  /// **'Collected'**
  String get collected;

  /// No description provided for @deliveredOn.
  ///
  /// In en, this message translates to:
  /// **'Delivered: {date}'**
  String deliveredOn(Object date);

  /// No description provided for @deliveryArchive.
  ///
  /// In en, this message translates to:
  /// **'Delivery Archive'**
  String get deliveryArchive;

  /// No description provided for @debtorsList.
  ///
  /// In en, this message translates to:
  /// **'Debtors List'**
  String get debtorsList;

  /// No description provided for @noDebtorsFound.
  ///
  /// In en, this message translates to:
  /// **'No debtors found.'**
  String get noDebtorsFound;

  /// No description provided for @noActiveOrders.
  ///
  /// In en, this message translates to:
  /// **'No active orders'**
  String get noActiveOrders;

  /// No description provided for @amount.
  ///
  /// In en, this message translates to:
  /// **'Amount'**
  String get amount;

  /// No description provided for @confirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm'**
  String get confirm;

  /// No description provided for @supplier.
  ///
  /// In en, this message translates to:
  /// **'Supplier'**
  String get supplier;

  /// No description provided for @newPurchase.
  ///
  /// In en, this message translates to:
  /// **'New Purchase'**
  String get newPurchase;

  /// No description provided for @priceChangedWarning.
  ///
  /// In en, this message translates to:
  /// **'Price changed! ({old} -> {newPrice})'**
  String priceChangedWarning(String old, String newPrice);

  /// No description provided for @addNewProduct.
  ///
  /// In en, this message translates to:
  /// **'Add New Product'**
  String get addNewProduct;

  /// No description provided for @confirmPurchase.
  ///
  /// In en, this message translates to:
  /// **'Confirm Purchase'**
  String get confirmPurchase;

  /// No description provided for @purchaseSaved.
  ///
  /// In en, this message translates to:
  /// **'Purchase saved successfully!'**
  String get purchaseSaved;

  /// No description provided for @selectSupplier.
  ///
  /// In en, this message translates to:
  /// **'Select Supplier'**
  String get selectSupplier;

  /// No description provided for @createSupplier.
  ///
  /// In en, this message translates to:
  /// **'Create \'{name}\''**
  String createSupplier(String name);

  /// No description provided for @itemsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No items} =1{1 Item} other{{count} Items}}'**
  String itemsCount(int count);

  /// No description provided for @searchSupplier.
  ///
  /// In en, this message translates to:
  /// **'Search Supplier'**
  String get searchSupplier;

  /// No description provided for @lastPrice.
  ///
  /// In en, this message translates to:
  /// **'Last: {price}'**
  String lastPrice(String price);

  /// No description provided for @orderDate.
  ///
  /// In en, this message translates to:
  /// **'Order Date'**
  String get orderDate;

  /// No description provided for @cancelOrder.
  ///
  /// In en, this message translates to:
  /// **'Cancel Order'**
  String get cancelOrder;

  /// No description provided for @cancelOrderConfirm.
  ///
  /// In en, this message translates to:
  /// **'Are you sure you want to cancel this order?'**
  String get cancelOrderConfirm;

  /// No description provided for @previewReceipt.
  ///
  /// In en, this message translates to:
  /// **'Preview Receipt'**
  String get previewReceipt;

  /// No description provided for @purchasePreview.
  ///
  /// In en, this message translates to:
  /// **'Purchase Preview'**
  String get purchasePreview;

  /// No description provided for @amountPaid.
  ///
  /// In en, this message translates to:
  /// **'Amount Paid'**
  String get amountPaid;

  /// No description provided for @confirmAndPay.
  ///
  /// In en, this message translates to:
  /// **'Confirm Payment & Receive Stock'**
  String get confirmAndPay;

  /// No description provided for @cashRegisterDeductionWarning.
  ///
  /// In en, this message translates to:
  /// **'Note: {amount} will be deducted from your cash register.'**
  String cashRegisterDeductionWarning(Object amount);

  /// No description provided for @items.
  ///
  /// In en, this message translates to:
  /// **'Items'**
  String get items;

  /// No description provided for @balanceMismatch.
  ///
  /// In en, this message translates to:
  /// **'Balances must match exactly. Please correct entries.'**
  String get balanceMismatch;

  /// No description provided for @seller.
  ///
  /// In en, this message translates to:
  /// **'Seller'**
  String get seller;

  /// No description provided for @editOrder.
  ///
  /// In en, this message translates to:
  /// **'Edit Order'**
  String get editOrder;

  /// No description provided for @addItem.
  ///
  /// In en, this message translates to:
  /// **'Add Item'**
  String get addItem;

  /// No description provided for @saveChanges.
  ///
  /// In en, this message translates to:
  /// **'Save Changes'**
  String get saveChanges;

  /// No description provided for @orderUpdated.
  ///
  /// In en, this message translates to:
  /// **'Order updated successfully'**
  String get orderUpdated;

  /// No description provided for @modifyOrder.
  ///
  /// In en, this message translates to:
  /// **'Modify Order'**
  String get modifyOrder;

  /// No description provided for @phoneNumber.
  ///
  /// In en, this message translates to:
  /// **'Phone Number'**
  String get phoneNumber;

  /// No description provided for @otp.
  ///
  /// In en, this message translates to:
  /// **'OTP'**
  String get otp;

  /// No description provided for @sendOtp.
  ///
  /// In en, this message translates to:
  /// **'Send OTP'**
  String get sendOtp;

  /// No description provided for @invalidPhone.
  ///
  /// In en, this message translates to:
  /// **'Invalid Algerian format (+213...)'**
  String get invalidPhone;

  /// No description provided for @switchToEmail.
  ///
  /// In en, this message translates to:
  /// **'Use Email Login'**
  String get switchToEmail;

  /// No description provided for @switchToPhone.
  ///
  /// In en, this message translates to:
  /// **'Use Phone Login'**
  String get switchToPhone;

  /// No description provided for @verifyAndLogin.
  ///
  /// In en, this message translates to:
  /// **'Verify & Login'**
  String get verifyAndLogin;

  /// No description provided for @paySupplier.
  ///
  /// In en, this message translates to:
  /// **'Pay Supplier'**
  String get paySupplier;

  /// No description provided for @searchForSupplier.
  ///
  /// In en, this message translates to:
  /// **'Search for a supplier'**
  String get searchForSupplier;

  /// No description provided for @supplierNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Supplier: {name}'**
  String supplierNameLabel(Object name);

  /// No description provided for @currentSupplierDebt.
  ///
  /// In en, this message translates to:
  /// **'Current Debt: {amount}'**
  String currentSupplierDebt(Object amount);

  /// No description provided for @soldeCaisse.
  ///
  /// In en, this message translates to:
  /// **'Cashbox Balance: {amount}'**
  String soldeCaisse(Object amount);

  /// No description provided for @insufficientCashbox.
  ///
  /// In en, this message translates to:
  /// **'Insufficient cashbox balance'**
  String get insufficientCashbox;

  /// No description provided for @supplierCreditWarning.
  ///
  /// In en, this message translates to:
  /// **'Warning: Overpayment will create credit of {amount}'**
  String supplierCreditWarning(Object amount);

  /// No description provided for @discrepancyReason.
  ///
  /// In en, this message translates to:
  /// **'Discrepancy Reason (Why is there a difference?)'**
  String get discrepancyReason;

  /// No description provided for @confirmWithDifference.
  ///
  /// In en, this message translates to:
  /// **'Confirm with Difference'**
  String get confirmWithDifference;

  /// No description provided for @lightMode.
  ///
  /// In en, this message translates to:
  /// **'Light Mode'**
  String get lightMode;

  /// No description provided for @darkMode.
  ///
  /// In en, this message translates to:
  /// **'Dark Mode'**
  String get darkMode;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @connect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// No description provided for @add.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get add;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @ok.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get ok;

  /// No description provided for @unknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get unknown;

  /// No description provided for @closingCashRegister.
  ///
  /// In en, this message translates to:
  /// **'Closing Cash Register'**
  String get closingCashRegister;

  /// No description provided for @addExpense.
  ///
  /// In en, this message translates to:
  /// **'Add Expense'**
  String get addExpense;

  /// No description provided for @expenseName.
  ///
  /// In en, this message translates to:
  /// **'Expense Name (e.g., Fuel)'**
  String get expenseName;

  /// No description provided for @amountDzd.
  ///
  /// In en, this message translates to:
  /// **'Amount (DZD)'**
  String get amountDzd;

  /// No description provided for @errorAddingExpense.
  ///
  /// In en, this message translates to:
  /// **'Error adding expense: {error}'**
  String errorAddingExpense(Object error);

  /// No description provided for @cashRegister.
  ///
  /// In en, this message translates to:
  /// **'Cash Register'**
  String get cashRegister;

  /// No description provided for @startYourDay.
  ///
  /// In en, this message translates to:
  /// **'Start your day'**
  String get startYourDay;

  /// No description provided for @currentBalance.
  ///
  /// In en, this message translates to:
  /// **'Current Balance'**
  String get currentBalance;

  /// No description provided for @actualCash.
  ///
  /// In en, this message translates to:
  /// **'Actual Cash:'**
  String get actualCash;

  /// No description provided for @difference.
  ///
  /// In en, this message translates to:
  /// **'Difference:'**
  String get difference;

  /// No description provided for @reasonLabel.
  ///
  /// In en, this message translates to:
  /// **'Reason: {reason}'**
  String reasonLabel(Object reason);

  /// No description provided for @registerClosed.
  ///
  /// In en, this message translates to:
  /// **'REGISTER CLOSED'**
  String get registerClosed;

  /// No description provided for @inflow.
  ///
  /// In en, this message translates to:
  /// **'In'**
  String get inflow;

  /// No description provided for @outflow.
  ///
  /// In en, this message translates to:
  /// **'Out'**
  String get outflow;

  /// No description provided for @transactions.
  ///
  /// In en, this message translates to:
  /// **'Transactions'**
  String get transactions;

  /// No description provided for @closeRegisterLong.
  ///
  /// In en, this message translates to:
  /// **'CLOSE REGISTER FOR TODAY'**
  String get closeRegisterLong;

  /// No description provided for @selectLanguage.
  ///
  /// In en, this message translates to:
  /// **'Select Language'**
  String get selectLanguage;

  /// No description provided for @english.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get english;

  /// No description provided for @arabic.
  ///
  /// In en, this message translates to:
  /// **'Arabic'**
  String get arabic;

  /// No description provided for @french.
  ///
  /// In en, this message translates to:
  /// **'French'**
  String get french;

  /// No description provided for @todaySales.
  ///
  /// In en, this message translates to:
  /// **'Today\'s Sales'**
  String get todaySales;

  /// No description provided for @errorLoadingSales.
  ///
  /// In en, this message translates to:
  /// **'Error: {error}'**
  String errorLoadingSales(Object error);

  /// No description provided for @tapForDetails.
  ///
  /// In en, this message translates to:
  /// **'Tap for details'**
  String get tapForDetails;

  /// No description provided for @unknownCustomer.
  ///
  /// In en, this message translates to:
  /// **'Unknown Customer'**
  String get unknownCustomer;

  /// No description provided for @unknownProduct.
  ///
  /// In en, this message translates to:
  /// **'Unknown Product'**
  String get unknownProduct;

  /// No description provided for @moreItems.
  ///
  /// In en, this message translates to:
  /// **' {count} more'**
  String moreItems(Object count);

  /// No description provided for @noItems.
  ///
  /// In en, this message translates to:
  /// **'No items'**
  String get noItems;

  /// No description provided for @totalAmountDzd.
  ///
  /// In en, this message translates to:
  /// **'Total: {amount} DZD'**
  String totalAmountDzd(Object amount);

  /// No description provided for @deliveryLabel.
  ///
  /// In en, this message translates to:
  /// **'Delivery: {date}'**
  String deliveryLabel(Object date);

  /// No description provided for @orderAcceptedMsg.
  ///
  /// In en, this message translates to:
  /// **'Order accepted! Delivery: {date}'**
  String orderAcceptedMsg(Object date);

  /// No description provided for @acceptanceFailed.
  ///
  /// In en, this message translates to:
  /// **'Acceptance failed: {error}'**
  String acceptanceFailed(Object error);

  /// No description provided for @deliveryConfirmedMsg.
  ///
  /// In en, this message translates to:
  /// **'✓ Delivery confirmed! Generating receipt...'**
  String get deliveryConfirmedMsg;

  /// No description provided for @deliveryFailed.
  ///
  /// In en, this message translates to:
  /// **'Delivery failed: {error}'**
  String deliveryFailed(Object error);

  /// No description provided for @noAuditLog.
  ///
  /// In en, this message translates to:
  /// **'No audit log found for this order yet.'**
  String get noAuditLog;

  /// No description provided for @noOrdersMsg.
  ///
  /// In en, this message translates to:
  /// **'No orders yet — you\'ll see new orders here instantly when customers place them'**
  String get noOrdersMsg;

  /// No description provided for @todaySalesTitle.
  ///
  /// In en, this message translates to:
  /// **'Today\'s Sales'**
  String get todaySalesTitle;

  /// No description provided for @refresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get refresh;

  /// No description provided for @noSalesToday.
  ///
  /// In en, this message translates to:
  /// **'No sales today'**
  String get noSalesToday;

  /// No description provided for @totalRevenue.
  ///
  /// In en, this message translates to:
  /// **'Total Revenue'**
  String get totalRevenue;

  /// No description provided for @vente.
  ///
  /// In en, this message translates to:
  /// **'sale'**
  String get vente;

  /// No description provided for @ventes.
  ///
  /// In en, this message translates to:
  /// **'sales'**
  String get ventes;

  /// No description provided for @directSale.
  ///
  /// In en, this message translates to:
  /// **'Direct Sale'**
  String get directSale;

  /// No description provided for @customerInconnu.
  ///
  /// In en, this message translates to:
  /// **'Unknown Client'**
  String get customerInconnu;

  /// No description provided for @paye.
  ///
  /// In en, this message translates to:
  /// **'Paid: {amount}'**
  String paye(Object amount);

  /// No description provided for @reste.
  ///
  /// In en, this message translates to:
  /// **'Remaining'**
  String get reste;

  /// No description provided for @whatsappError.
  ///
  /// In en, this message translates to:
  /// **'Could not open WhatsApp: {error}'**
  String whatsappError(Object error);

  /// No description provided for @productAlreadyInList.
  ///
  /// In en, this message translates to:
  /// **'Product already in list'**
  String get productAlreadyInList;

  /// No description provided for @selectSupplierAndItems.
  ///
  /// In en, this message translates to:
  /// **'Please select a supplier and add items'**
  String get selectSupplierAndItems;

  /// No description provided for @purchaseCompleted.
  ///
  /// In en, this message translates to:
  /// **'Purchase Completed'**
  String get purchaseCompleted;

  /// No description provided for @purchaseIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Purchase ID: {id}'**
  String purchaseIdLabel(Object id);

  /// No description provided for @supplierLabel.
  ///
  /// In en, this message translates to:
  /// **'Supplier:'**
  String get supplierLabel;

  /// No description provided for @totalPurchaseLabel.
  ///
  /// In en, this message translates to:
  /// **'Total: {amount}'**
  String totalPurchaseLabel(Object amount);

  /// No description provided for @costTrackingEnabled.
  ///
  /// In en, this message translates to:
  /// **'Cost tracking enabled'**
  String get costTrackingEnabled;

  /// No description provided for @inventoryUpdated.
  ///
  /// In en, this message translates to:
  /// **'Inventory updated'**
  String get inventoryUpdated;

  /// No description provided for @purchaseReceiptTitle.
  ///
  /// In en, this message translates to:
  /// **'Purchase Receipt: {name}'**
  String purchaseReceiptTitle(Object name);

  /// No description provided for @qty.
  ///
  /// In en, this message translates to:
  /// **'Qty'**
  String get qty;

  /// No description provided for @priceDa.
  ///
  /// In en, this message translates to:
  /// **'Price (DA)'**
  String get priceDa;

  /// No description provided for @discPercent.
  ///
  /// In en, this message translates to:
  /// **'Disc %'**
  String get discPercent;

  /// No description provided for @expectedBalance.
  ///
  /// In en, this message translates to:
  /// **'Expected Balance'**
  String get expectedBalance;

  /// No description provided for @appliedDiscount.
  ///
  /// In en, this message translates to:
  /// **'Applied Discount'**
  String get appliedDiscount;

  /// No description provided for @totalBalance.
  ///
  /// In en, this message translates to:
  /// **'Total Balance'**
  String get totalBalance;

  /// No description provided for @paymentMade.
  ///
  /// In en, this message translates to:
  /// **'Payment Made'**
  String get paymentMade;

  /// No description provided for @newBalance.
  ///
  /// In en, this message translates to:
  /// **'New Balance'**
  String get newBalance;

  /// No description provided for @footerText.
  ///
  /// In en, this message translates to:
  /// **'Thank you for your business!'**
  String get footerText;

  /// No description provided for @thankYou.
  ///
  /// In en, this message translates to:
  /// **'Thank You'**
  String get thankYou;

  /// No description provided for @orderDetails.
  ///
  /// In en, this message translates to:
  /// **'Order Details'**
  String get orderDetails;

  /// No description provided for @unitPrice.
  ///
  /// In en, this message translates to:
  /// **'Unit Price'**
  String get unitPrice;

  /// No description provided for @archiveReceipt.
  ///
  /// In en, this message translates to:
  /// **'Receipt Archive'**
  String get archiveReceipt;

  /// No description provided for @syncStatus.
  ///
  /// In en, this message translates to:
  /// **'Sync Status'**
  String get syncStatus;

  /// No description provided for @startingSync.
  ///
  /// In en, this message translates to:
  /// **'Starting Sync...'**
  String get startingSync;

  /// No description provided for @syncCycleComplete.
  ///
  /// In en, this message translates to:
  /// **'Sync Cycle Complete'**
  String get syncCycleComplete;

  /// No description provided for @syncResetRetry.
  ///
  /// In en, this message translates to:
  /// **'Sync state reset. Try syncing again.'**
  String get syncResetRetry;

  /// No description provided for @syncQueueEmpty.
  ///
  /// In en, this message translates to:
  /// **'Sync queue is empty'**
  String get syncQueueEmpty;

  /// No description provided for @enterNewPassword.
  ///
  /// In en, this message translates to:
  /// **'Please enter a new password'**
  String get enterNewPassword;

  /// No description provided for @passwordUpdated.
  ///
  /// In en, this message translates to:
  /// **'Password updated successfully!'**
  String get passwordUpdated;

  /// No description provided for @resetPassword.
  ///
  /// In en, this message translates to:
  /// **'Reset Password'**
  String get resetPassword;

  /// No description provided for @otpSent.
  ///
  /// In en, this message translates to:
  /// **'OTP sent successfully'**
  String get otpSent;

  /// No description provided for @insufficientFunds.
  ///
  /// In en, this message translates to:
  /// **'Insufficient Funds'**
  String get insufficientFunds;

  /// No description provided for @paymentRecordedSharing.
  ///
  /// In en, this message translates to:
  /// **'Payment recorded. Sharing...'**
  String get paymentRecordedSharing;

  /// No description provided for @changeLanguage.
  ///
  /// In en, this message translates to:
  /// **'Change Language'**
  String get changeLanguage;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @home.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get home;

  /// No description provided for @errorLoadingHistory.
  ///
  /// In en, this message translates to:
  /// **'Error loading history: {error}'**
  String errorLoadingHistory(Object error);

  /// No description provided for @purchaseReceipt.
  ///
  /// In en, this message translates to:
  /// **'Purchase Receipt: {name}'**
  String purchaseReceipt(String name);

  /// No description provided for @dbErrorCostTracking.
  ///
  /// In en, this message translates to:
  /// **'DB Error: Cost tracking missing. Run SQL setup.'**
  String get dbErrorCostTracking;

  /// No description provided for @discountPercentShort.
  ///
  /// In en, this message translates to:
  /// **'Disc %'**
  String get discountPercentShort;

  /// No description provided for @refreshData.
  ///
  /// In en, this message translates to:
  /// **'Refresh data'**
  String get refreshData;

  /// No description provided for @pendingOrdersMessage.
  ///
  /// In en, this message translates to:
  /// **'You have {count, plural, =0{no pending orders} =1{1 pending order} other{{count} pending orders}}'**
  String pendingOrdersMessage(num count);

  /// No description provided for @deleteArchive.
  ///
  /// In en, this message translates to:
  /// **'Delete Archive'**
  String get deleteArchive;

  /// No description provided for @deleteScopePrompt.
  ///
  /// In en, this message translates to:
  /// **'Delete one order or all orders?'**
  String get deleteScopePrompt;

  /// No description provided for @singleOrder.
  ///
  /// In en, this message translates to:
  /// **'Single Order'**
  String get singleOrder;

  /// No description provided for @selectOrderToDelete.
  ///
  /// In en, this message translates to:
  /// **'Select Order to Delete'**
  String get selectOrderToDelete;

  /// No description provided for @chooseAction.
  ///
  /// In en, this message translates to:
  /// **'Choose Action'**
  String get chooseAction;

  /// No description provided for @downloadThenDelete.
  ///
  /// In en, this message translates to:
  /// **'Download then Delete'**
  String get downloadThenDelete;

  /// No description provided for @deleteOnly.
  ///
  /// In en, this message translates to:
  /// **'Delete Only'**
  String get deleteOnly;

  /// No description provided for @orderDeletedSuccess.
  ///
  /// In en, this message translates to:
  /// **'Order permanently removed from local storage'**
  String get orderDeletedSuccess;

  /// No description provided for @deleteOrdersCount.
  ///
  /// In en, this message translates to:
  /// **'Delete {count} orders'**
  String deleteOrdersCount(Object count);

  /// No description provided for @batchDeletePrompt.
  ///
  /// In en, this message translates to:
  /// **'Do you want to download receipts before deleting these orders from local archive?'**
  String get batchDeletePrompt;

  /// No description provided for @localArchiveCleared.
  ///
  /// In en, this message translates to:
  /// **'Local archive permanently cleared'**
  String get localArchiveCleared;

  /// No description provided for @selectAll.
  ///
  /// In en, this message translates to:
  /// **'Select All'**
  String get selectAll;

  /// No description provided for @deleteSelected.
  ///
  /// In en, this message translates to:
  /// **'Delete Selected'**
  String get deleteSelected;

  /// No description provided for @enterSelectionMode.
  ///
  /// In en, this message translates to:
  /// **'Enter Selection Mode'**
  String get enterSelectionMode;

  /// No description provided for @expectedOn.
  ///
  /// In en, this message translates to:
  /// **'Expected on'**
  String get expectedOn;

  /// No description provided for @products.
  ///
  /// In en, this message translates to:
  /// **'Products'**
  String get products;

  /// No description provided for @viewReceiptPdf.
  ///
  /// In en, this message translates to:
  /// **'View Receipt (PDF)'**
  String get viewReceiptPdf;

  /// No description provided for @customer.
  ///
  /// In en, this message translates to:
  /// **'Customer'**
  String get customer;

  /// No description provided for @acceptedExpected.
  ///
  /// In en, this message translates to:
  /// **'Accepted - Expected: {date}'**
  String acceptedExpected(Object date);

  /// No description provided for @client.
  ///
  /// In en, this message translates to:
  /// **'Client'**
  String get client;

  /// No description provided for @clientLabel.
  ///
  /// In en, this message translates to:
  /// **'Client:'**
  String get clientLabel;

  /// No description provided for @telLabel.
  ///
  /// In en, this message translates to:
  /// **'Tel:'**
  String get telLabel;

  /// No description provided for @addressLabel.
  ///
  /// In en, this message translates to:
  /// **'Address:'**
  String get addressLabel;

  /// No description provided for @totalPurchase.
  ///
  /// In en, this message translates to:
  /// **'Total Purchase'**
  String get totalPurchase;

  /// No description provided for @paymentReceipt.
  ///
  /// In en, this message translates to:
  /// **'Payment Receipt'**
  String get paymentReceipt;

  /// No description provided for @purchaseInvoice.
  ///
  /// In en, this message translates to:
  /// **'Purchase Invoice'**
  String get purchaseInvoice;

  /// No description provided for @salesInvoice.
  ///
  /// In en, this message translates to:
  /// **'Sales Invoice'**
  String get salesInvoice;

  /// No description provided for @paymentMethod.
  ///
  /// In en, this message translates to:
  /// **'Payment Method'**
  String get paymentMethod;

  /// No description provided for @cash.
  ///
  /// In en, this message translates to:
  /// **'Cash'**
  String get cash;

  /// No description provided for @bankTransfer.
  ///
  /// In en, this message translates to:
  /// **'Bank Transfer'**
  String get bankTransfer;

  /// No description provided for @check.
  ///
  /// In en, this message translates to:
  /// **'Check'**
  String get check;

  /// No description provided for @other.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get other;

  /// No description provided for @addMoney.
  ///
  /// In en, this message translates to:
  /// **'Add Money'**
  String get addMoney;

  /// No description provided for @entryReason.
  ///
  /// In en, this message translates to:
  /// **'Entry Reason (e.g., Found Money)'**
  String get entryReason;

  /// No description provided for @transferBtn.
  ///
  /// In en, this message translates to:
  /// **'Transfer'**
  String get transferBtn;

  /// No description provided for @transferMoney.
  ///
  /// In en, this message translates to:
  /// **'Transfer Money'**
  String get transferMoney;

  /// No description provided for @transferBetweenRegisters.
  ///
  /// In en, this message translates to:
  /// **'Transfer Between Registers'**
  String get transferBetweenRegisters;

  /// No description provided for @currentRegister.
  ///
  /// In en, this message translates to:
  /// **'Current Register'**
  String get currentRegister;

  /// No description provided for @selectTargetRegister.
  ///
  /// In en, this message translates to:
  /// **'Select Target Register'**
  String get selectTargetRegister;

  /// No description provided for @amountToTransfer.
  ///
  /// In en, this message translates to:
  /// **'Amount to Transfer'**
  String get amountToTransfer;

  /// No description provided for @confirmTransfer.
  ///
  /// In en, this message translates to:
  /// **'Confirm Transfer'**
  String get confirmTransfer;

  /// No description provided for @transferCompleted.
  ///
  /// In en, this message translates to:
  /// **'Transfer completed successfully!'**
  String get transferCompleted;

  /// No description provided for @insufficientBalance.
  ///
  /// In en, this message translates to:
  /// **'Insufficient balance'**
  String get insufficientBalance;

  /// No description provided for @selectRegisterFirst.
  ///
  /// In en, this message translates to:
  /// **'Select target register first'**
  String get selectRegisterFirst;

  /// No description provided for @transferOut.
  ///
  /// In en, this message translates to:
  /// **'Transfer Out'**
  String get transferOut;

  /// No description provided for @transferIn.
  ///
  /// In en, this message translates to:
  /// **'Transfer In'**
  String get transferIn;

  /// No description provided for @transferTo.
  ///
  /// In en, this message translates to:
  /// **'Transfer to {name}'**
  String transferTo(String name);

  /// No description provided for @transferFrom.
  ///
  /// In en, this message translates to:
  /// **'Transfer from {name}'**
  String transferFrom(String name);

  /// No description provided for @totalExpenses.
  ///
  /// In en, this message translates to:
  /// **'Total Expenses'**
  String get totalExpenses;

  /// No description provided for @expenseDetails.
  ///
  /// In en, this message translates to:
  /// **'Expense Details'**
  String get expenseDetails;

  /// No description provided for @thisWeek.
  ///
  /// In en, this message translates to:
  /// **'This Week'**
  String get thisWeek;

  /// No description provided for @thisMonth.
  ///
  /// In en, this message translates to:
  /// **'This Month'**
  String get thisMonth;

  /// No description provided for @allPeriods.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get allPeriods;

  /// No description provided for @today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get today;

  /// No description provided for @noExpensesRecorded.
  ///
  /// In en, this message translates to:
  /// **'No expenses recorded in this period'**
  String get noExpensesRecorded;

  /// No description provided for @salesVolume.
  ///
  /// In en, this message translates to:
  /// **'Sales Volume'**
  String get salesVolume;

  /// No description provided for @totalPurchases.
  ///
  /// In en, this message translates to:
  /// **'Total Purchases'**
  String get totalPurchases;

  /// No description provided for @fifoProfit.
  ///
  /// In en, this message translates to:
  /// **'Profit (FIFO)'**
  String get fifoProfit;

  /// No description provided for @salesDetails.
  ///
  /// In en, this message translates to:
  /// **'Sales Details'**
  String get salesDetails;

  /// No description provided for @purchaseDetails.
  ///
  /// In en, this message translates to:
  /// **'Purchase Details'**
  String get purchaseDetails;

  /// No description provided for @noSalesRecorded.
  ///
  /// In en, this message translates to:
  /// **'No sales recorded for this period'**
  String get noSalesRecorded;

  /// No description provided for @noPurchasesRecorded.
  ///
  /// In en, this message translates to:
  /// **'No purchases recorded for this period'**
  String get noPurchasesRecorded;

  /// No description provided for @liquidity.
  ///
  /// In en, this message translates to:
  /// **'Total Liquidity'**
  String get liquidity;

  /// No description provided for @myRegister.
  ///
  /// In en, this message translates to:
  /// **'My Register'**
  String get myRegister;

  /// No description provided for @scanQrCode.
  ///
  /// In en, this message translates to:
  /// **'Scan QR Code'**
  String get scanQrCode;

  /// No description provided for @noProductFoundForCode.
  ///
  /// In en, this message translates to:
  /// **'No product found for this code'**
  String get noProductFoundForCode;

  /// No description provided for @addToCart.
  ///
  /// In en, this message translates to:
  /// **'Add to Cart'**
  String get addToCart;

  /// No description provided for @scanAnother.
  ///
  /// In en, this message translates to:
  /// **'Scan Another'**
  String get scanAnother;

  /// No description provided for @flashlight.
  ///
  /// In en, this message translates to:
  /// **'Flashlight'**
  String get flashlight;

  /// No description provided for @editProduct.
  ///
  /// In en, this message translates to:
  /// **'Edit Product'**
  String get editProduct;

  /// No description provided for @productNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Product Name *'**
  String get productNameLabel;

  /// No description provided for @retailSellingPriceLabel.
  ///
  /// In en, this message translates to:
  /// **'Retail Selling Price (Per Unit) *'**
  String get retailSellingPriceLabel;

  /// No description provided for @wholesaleSellingPriceLabel.
  ///
  /// In en, this message translates to:
  /// **'Wholesale Selling Price (Per Carton) *'**
  String get wholesaleSellingPriceLabel;

  /// No description provided for @piecesPerCartonLabel.
  ///
  /// In en, this message translates to:
  /// **'Pieces Per Carton *'**
  String get piecesPerCartonLabel;

  /// No description provided for @categoryOptional.
  ///
  /// In en, this message translates to:
  /// **'Category (Optional)'**
  String get categoryOptional;

  /// No description provided for @referenceOptional.
  ///
  /// In en, this message translates to:
  /// **'Reference (Optional)'**
  String get referenceOptional;

  /// No description provided for @buyingPriceOptional.
  ///
  /// In en, this message translates to:
  /// **'Buying Price (Optional)'**
  String get buyingPriceOptional;

  /// No description provided for @initialStockOptional.
  ///
  /// In en, this message translates to:
  /// **'Initial Stock Quantity (Optional)'**
  String get initialStockOptional;

  /// No description provided for @barcodeOptional.
  ///
  /// In en, this message translates to:
  /// **'Barcode / SKU (Optional)'**
  String get barcodeOptional;

  /// No description provided for @brandOptional.
  ///
  /// In en, this message translates to:
  /// **'Brand (Optional)'**
  String get brandOptional;

  /// No description provided for @updateProduct.
  ///
  /// In en, this message translates to:
  /// **'Update Product'**
  String get updateProduct;

  /// No description provided for @saveProduct.
  ///
  /// In en, this message translates to:
  /// **'Save Product'**
  String get saveProduct;

  /// No description provided for @supplierDebts.
  ///
  /// In en, this message translates to:
  /// **'Supplier Debts'**
  String get supplierDebts;

  /// No description provided for @customerDebts.
  ///
  /// In en, this message translates to:
  /// **'Customer Debts'**
  String get customerDebts;

  /// No description provided for @highestDebt.
  ///
  /// In en, this message translates to:
  /// **'Highest Debt'**
  String get highestDebt;

  /// No description provided for @lowestDebt.
  ///
  /// In en, this message translates to:
  /// **'Lowest Debt'**
  String get lowestDebt;

  /// No description provided for @nameAZ.
  ///
  /// In en, this message translates to:
  /// **'Name (A-Z)'**
  String get nameAZ;

  /// No description provided for @searchCustomers.
  ///
  /// In en, this message translates to:
  /// **'Search customers...'**
  String get searchCustomers;

  /// No description provided for @searchSuppliers.
  ///
  /// In en, this message translates to:
  /// **'Search suppliers...'**
  String get searchSuppliers;

  /// No description provided for @noCustomersWithDebt.
  ///
  /// In en, this message translates to:
  /// **'No customers with outstanding debts'**
  String get noCustomersWithDebt;

  /// No description provided for @noSuppliersWithDebt.
  ///
  /// In en, this message translates to:
  /// **'No suppliers with outstanding debts'**
  String get noSuppliersWithDebt;

  /// No description provided for @myTargets.
  ///
  /// In en, this message translates to:
  /// **'My Targets'**
  String get myTargets;

  /// No description provided for @targetsAndProgress.
  ///
  /// In en, this message translates to:
  /// **'Targets & Progress'**
  String get targetsAndProgress;

  /// No description provided for @monthlyRevenueTarget.
  ///
  /// In en, this message translates to:
  /// **'Monthly Revenue Goal'**
  String get monthlyRevenueTarget;

  /// No description provided for @monthlyCollectionsTarget.
  ///
  /// In en, this message translates to:
  /// **'Monthly Collections Goal'**
  String get monthlyCollectionsTarget;

  /// No description provided for @dailyPaceTarget.
  ///
  /// In en, this message translates to:
  /// **'Recommended Daily Pace'**
  String get dailyPaceTarget;

  /// No description provided for @todayProgress.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get todayProgress;

  /// No description provided for @pendingSyncLabel.
  ///
  /// In en, this message translates to:
  /// **'Pending sync'**
  String get pendingSyncLabel;

  /// No description provided for @offlineCachedLabel.
  ///
  /// In en, this message translates to:
  /// **'Offline (cached data)'**
  String get offlineCachedLabel;

  /// No description provided for @activeChallenge.
  ///
  /// In en, this message translates to:
  /// **'Active Challenge'**
  String get activeChallenge;

  /// No description provided for @aheadOfPace.
  ///
  /// In en, this message translates to:
  /// **'On track'**
  String get aheadOfPace;

  /// No description provided for @behindPace.
  ///
  /// In en, this message translates to:
  /// **'Behind pace'**
  String get behindPace;

  /// No description provided for @remainingToGoal.
  ///
  /// In en, this message translates to:
  /// **'Remaining to goal'**
  String get remainingToGoal;

  /// No description provided for @daysRemainingCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day left} other{{count} days left}}'**
  String daysRemainingCount(int count);

  /// No description provided for @noTargetsAssignedYet.
  ///
  /// In en, this message translates to:
  /// **'No active targets have been assigned yet by management.'**
  String get noTargetsAssignedYet;

  /// No description provided for @annualBreakdown.
  ///
  /// In en, this message translates to:
  /// **'Annual Breakdown'**
  String get annualBreakdown;

  /// No description provided for @todaysCollections.
  ///
  /// In en, this message translates to:
  /// **'Today\'s Collections'**
  String get todaysCollections;

  /// No description provided for @stockAndInventory.
  ///
  /// In en, this message translates to:
  /// **'Stock & Inventory'**
  String get stockAndInventory;

  /// No description provided for @registerOpenLabel.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get registerOpenLabel;

  /// No description provided for @registerClosedLabel.
  ///
  /// In en, this message translates to:
  /// **'Closed today'**
  String get registerClosedLabel;

  /// No description provided for @goalAchievedLabel.
  ///
  /// In en, this message translates to:
  /// **'Goal Achieved'**
  String get goalAchievedLabel;

  /// No description provided for @surplusLabel.
  ///
  /// In en, this message translates to:
  /// **'Surplus'**
  String get surplusLabel;

  /// No description provided for @collectionRemindersToday.
  ///
  /// In en, this message translates to:
  /// **'Today\'s Collection Reminders'**
  String get collectionRemindersToday;

  /// No description provided for @unassignedLabel.
  ///
  /// In en, this message translates to:
  /// **'Unassigned'**
  String get unassignedLabel;

  /// No description provided for @mineOrdersFilter.
  ///
  /// In en, this message translates to:
  /// **'Mine'**
  String get mineOrdersFilter;

  /// No description provided for @allOrdersFilter.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get allOrdersFilter;

  /// No description provided for @tapToViewOrders.
  ///
  /// In en, this message translates to:
  /// **'Tap to view orders'**
  String get tapToViewOrders;

  /// No description provided for @activeShiftLabel.
  ///
  /// In en, this message translates to:
  /// **'Shift Active'**
  String get activeShiftLabel;

  /// No description provided for @closedShiftLabel.
  ///
  /// In en, this message translates to:
  /// **'Shift Closed'**
  String get closedShiftLabel;

  /// No description provided for @stockAvailableCount.
  ///
  /// In en, this message translates to:
  /// **'Stock: {count}'**
  String stockAvailableCount(String count);

  /// No description provided for @stockOutOfStock.
  ///
  /// In en, this message translates to:
  /// **'Out of Stock'**
  String get stockOutOfStock;

  /// No description provided for @stockLowLabel.
  ///
  /// In en, this message translates to:
  /// **'Low Stock'**
  String get stockLowLabel;

  /// No description provided for @stockInStockLabel.
  ///
  /// In en, this message translates to:
  /// **'In Stock'**
  String get stockInStockLabel;

  /// No description provided for @stockExceedsWarning.
  ///
  /// In en, this message translates to:
  /// **'Exceeds stock ({count} short)'**
  String stockExceedsWarning(String count);

  /// No description provided for @turnoverSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Invoices & orders'**
  String get turnoverSubtitle;

  /// No description provided for @zeroBalanceHint.
  ///
  /// In en, this message translates to:
  /// **'No activity yet'**
  String get zeroBalanceHint;

  /// No description provided for @debtSettledPill.
  ///
  /// In en, this message translates to:
  /// **'Settled'**
  String get debtSettledPill;

  /// No description provided for @debtDuePill.
  ///
  /// In en, this message translates to:
  /// **'Due'**
  String get debtDuePill;

  /// No description provided for @debtZeroHint.
  ///
  /// In en, this message translates to:
  /// **'Balance settled'**
  String get debtZeroHint;

  /// No description provided for @statusConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Confirmed'**
  String get statusConfirmed;

  /// No description provided for @statusDelivering.
  ///
  /// In en, this message translates to:
  /// **'Delivering'**
  String get statusDelivering;

  /// No description provided for @statusCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get statusCancelled;

  /// No description provided for @driverAssigned.
  ///
  /// In en, this message translates to:
  /// **'Driver assigned'**
  String get driverAssigned;

  /// No description provided for @detailsPill.
  ///
  /// In en, this message translates to:
  /// **'Ledger'**
  String get detailsPill;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['ar', 'en', 'fr'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ar':
      return AppLocalizationsAr();
    case 'en':
      return AppLocalizationsEn();
    case 'fr':
      return AppLocalizationsFr();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
