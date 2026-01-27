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
  /// **'TOTAL:'**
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
  /// **'Today\'s Cash'**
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
  /// **'Previous Debt:'**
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
  /// **'Invalid amount'**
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

  /// No description provided for @openingBalance.
  ///
  /// In en, this message translates to:
  /// **'Opening Balance'**
  String get openingBalance;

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

  /// No description provided for @initialCashPrompt.
  ///
  /// In en, this message translates to:
  /// **'Please enter the cash amount taken from the store this morning.'**
  String get initialCashPrompt;

  /// No description provided for @foodAllowanceDeduction.
  ///
  /// In en, this message translates to:
  /// **'* A 250 DZD deduction will be applied for food expenses.'**
  String get foodAllowanceDeduction;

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
  /// **'Price changed from {oldPrice} to {newPrice}. Intentional?'**
  String priceChangedWarning(Object newPrice, Object oldPrice);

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
  /// **'Create new supplier: {name}'**
  String createSupplier(Object name);

  /// No description provided for @itemsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} items'**
  String itemsCount(Object count);

  /// No description provided for @searchSupplier.
  ///
  /// In en, this message translates to:
  /// **'Search Supplier'**
  String get searchSupplier;

  /// No description provided for @lastPrice.
  ///
  /// In en, this message translates to:
  /// **'Last: {price}'**
  String lastPrice(Object price);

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
