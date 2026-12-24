// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Arabic (`ar`).
class AppLocalizationsAr extends AppLocalizations {
  AppLocalizationsAr([String locale = 'ar']) : super(locale);

  @override
  String get appTitle => 'ستور فلو';

  @override
  String get categories => 'الفئات';

  @override
  String get selectCategory => 'اختر الفئة';

  @override
  String get loading => 'جاري التحميل...';

  @override
  String get error => 'خطأ';

  @override
  String get retry => 'إعادة المحاولة';

  @override
  String get noCategories => 'لا توجد فئات متاحة';

  @override
  String get login => 'تسجيل الدخول';

  @override
  String get email => 'البريد الإلكتروني';

  @override
  String get password => 'كلمة المرور';

  @override
  String get logout => 'تسجيل الخروج';

  @override
  String get errorLoadingCategories => 'فشل تحميل الفئات';

  @override
  String get searchProduct => 'ابحث عن منتج...';

  @override
  String get searchProductHint => 'بحث بالاسم، العلامة أو المرجع';

  @override
  String get byCategory => 'حسب الفئة';

  @override
  String get byBrand => 'حسب العلامة التجارية';

  @override
  String get noProducts => 'لا توجد منتجات حالياً';

  @override
  String coulissage(Object count) {
    return 'التعبئة: $count';
  }

  @override
  String retailPrice(Object price) {
    return 'سعر التجزئة: $price';
  }

  @override
  String wholesalePrice(Object price) {
    return 'سعر الجملة: $price';
  }

  @override
  String get quantity => 'الكمية';

  @override
  String bestPriceAlert(Object count) {
    return 'الأفضل: اشترِ $count+ للحصول على سعر أفضل!';
  }

  @override
  String get total => 'الإجمالي';

  @override
  String get cart => 'السلة';

  @override
  String get clearCart => 'تفريغ السلة';

  @override
  String get clearCartConfirm => 'هل أنت متأكد من رغبتك في حذف جميع العناصر؟';

  @override
  String get no => 'لا';

  @override
  String get yes => 'نعم';

  @override
  String get cartEmpty => 'السلة فارغة';

  @override
  String cartonUnitFormat(Object cartons, Object units) {
    return '$cartons كرتون + $units قطعة';
  }

  @override
  String get confirmOrder => 'تأكيد الطلب';

  @override
  String get whatsappGreeting => 'مرحباً، لدي طلب جديد:\n\n';

  @override
  String whatsappQuantity(Object qty) {
    return '  الكمية: $qty\n';
  }

  @override
  String whatsappPrice(Object price) {
    return '  السعر: $price\n\n';
  }

  @override
  String whatsappTotal(Object total) {
    return 'المبلغ الإجمالي: $total دج\n';
  }

  @override
  String get whatsappThanks => 'شكراً لكم!';

  @override
  String get signup => 'إنشاء حساب';

  @override
  String get signupSuccess => 'تم إنشاء الحساب! تحقق من بريدك لتأكيد التسجيل.';

  @override
  String get newAccount => 'إنشاء حساب جديد';

  @override
  String get forgotPassword => 'هل نسيت كلمة المرور؟';

  @override
  String get resetEmailSent => 'تم إرسال بريد إعادة تعيين كلمة المرور!';

  @override
  String get enterEmail => 'يرجى إدخال بريدك الإلكتروني';

  @override
  String get fullName => 'الاسم الكامل';

  @override
  String get confirmPassword => 'تأكيد كلمة المرور';

  @override
  String get whatsappNumber => 'رقم الواتساب';

  @override
  String get passwordsDoNotMatch => 'كلمات المرور غير متطابقة';

  @override
  String get registrationSuccess => 'تم التسجيل بنجاح! يرجى تسجيل الدخول.';

  @override
  String get customerDashboard => 'لوحة تحكم الزبون';

  @override
  String get driverDashboard => 'لوحة تحكم البائع';

  @override
  String get adminDashboard => 'لوحة تحكم المسؤول';

  @override
  String get totalSpent => 'إجمالي المبلغ لمتعامل به معنا';

  @override
  String get debt => 'الدين الخاص بك';

  @override
  String get personalInformation => 'معلوماتي';

  @override
  String get currentOrders => 'الطلبات الحالية';

  @override
  String get goToProducts => 'أتصف المنتجات';

  @override
  String get contactUs => 'اتصل بنا';

  @override
  String get orderId => 'رقم الطلب';

  @override
  String get status => 'الحالة';

  @override
  String get pending => 'قيد الانتظار';

  @override
  String get shipped => 'قيد الشحن';

  @override
  String get delivered => 'تم التوصيل';

  @override
  String get cancelled => 'ملغى';

  @override
  String get assignedOrders => 'الطلبات المعينة';

  @override
  String get confirmDelivery => 'تأكيد التوصيل';

  @override
  String get deleteAll => 'حذف الكل';

  @override
  String get paidAmount => 'المبلغ المدفوع';

  @override
  String get location => 'الموقع (المدينة/العنوان)';

  @override
  String get address => 'العنوان';

  @override
  String get contactStore => 'التواصل مع المتجر عبر واتساب';

  @override
  String get save => 'حفظ';

  @override
  String get deliveryDate => 'تاريخ التوصيل';

  @override
  String get customersList => 'قائمة الزبائن';

  @override
  String get assignDriver => 'تعيين بائع';

  @override
  String get editData => 'تعديل البيانات';

  @override
  String get currency => 'دج';

  @override
  String get lastOrder => 'النوة الخصية';

  @override
  String get todaysCash => 'إيرادات اليوم';

  @override
  String get toDeliver => 'للتوصيل';

  @override
  String get paidInFull => 'مدفوع بالكامل';

  @override
  String get paidInFullSubtitle => 'تم الدفع بالكامل';

  @override
  String get paidNothing => 'لم يتم الدفع';

  @override
  String get paidNothingSubtitle => 'لم يدفع شيء';

  @override
  String get viewDeliveryArchive => 'عرض أرشيف التوصيل';

  @override
  String warningRole(Object role) {
    return 'تحذير: دور حسابك هو \"$role\". يجب أن تكون \"بائع\" لرؤية الطلبات الجديدة وقبولها.';
  }

  @override
  String get noAssignedOrders => 'لا توجد طلبات معينة';

  @override
  String get newDirectSale => 'بيع مباشر جديد';

  @override
  String get completeSale => 'إتمام البيع';

  @override
  String get walkInCustomer => 'زبون عابر';

  @override
  String get enterCustomerDetails => 'أدخل تفاصيل الزبون (اختياري)';

  @override
  String get allOrders => 'عرض جميع الطلبات';

  @override
  String get name => 'الاسم';

  @override
  String get phone => 'الهاتف';

  @override
  String get acceptOrderTitle => 'قبول الطلب؟';

  @override
  String get newOrderAmount => 'مبلغ الطلب الجديد:';

  @override
  String get previousDebt => 'الدين السابق';

  @override
  String get totalDue => 'الإجمالي المستحق';

  @override
  String get confirmAcceptance => 'تأكيد القبول';

  @override
  String get discountAmount => 'مبلغ الخصم';

  @override
  String get netToPay => 'الصافي للدفع:';

  @override
  String get payDebtOnly => 'دفع الدين فقط';

  @override
  String get searchCustomerDebt => 'البحث عن زبون عليه دين';

  @override
  String customerName(Object name) {
    return 'الزبون: $name';
  }

  @override
  String currentDebt(Object amount) {
    return 'الدين الحالي: $amount';
  }

  @override
  String amountReceived(Object currency) {
    return 'المبلغ المستلم ($currency)';
  }

  @override
  String get confirmAndPrint => 'تأكيد وطباعة';

  @override
  String get viewAndAccept => 'عرض وقبول';

  @override
  String get noCustomerLinked => 'لا يوجد زبون مرتبط';

  @override
  String get invalidAmount => 'مبلغ غير صالح';

  @override
  String get discount => 'خصم';

  @override
  String get noArchivedDeliveries => 'لم يتم العثور على عمليات تسليم مؤرشفة.';

  @override
  String get collected => 'تم تحصيلها';

  @override
  String deliveredOn(Object date) {
    return 'تم التوصيل في: $date';
  }

  @override
  String get deliveryArchive => 'أرشيف التوصيل';

  @override
  String get debtorsList => 'قائمة المدينين';

  @override
  String get noDebtorsFound => 'لم يتم العثور على مدينين.';

  @override
  String get noActiveOrders => 'لا توجد طلبات نشطة';

  @override
  String get amount => 'المبلغ';

  @override
  String get confirm => 'تأكيد';

  @override
  String get supplier => 'المورد';

  @override
  String get newPurchase => 'شراء جديد';

  @override
  String priceChangedWarning(String old, String newPrice) {
    return 'تغير السعر! ($old -> $newPrice)';
  }

  @override
  String get addNewProduct => 'إضافة منتج جديد';

  @override
  String get confirmPurchase => 'تأكيد الشراء';

  @override
  String get purchaseSaved => 'تم حفظ الشراء بنجاح!';

  @override
  String get selectSupplier => 'اختر المورد';

  @override
  String createSupplier(String name) {
    return 'إنشاء \'$name\'';
  }

  @override
  String itemsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count عنصر',
      few: '$count عناصر',
      two: 'عنصران',
      one: 'عنصر واحد',
      zero: 'لا توجد عناصر',
    );
    return '$_temp0';
  }

  @override
  String get searchSupplier => 'البحث عن مورد';

  @override
  String lastPrice(String price) {
    return 'السابق: $price';
  }

  @override
  String get orderDate => 'تاريخ الطلب';

  @override
  String get cancelOrder => 'إلغاء الطلب';

  @override
  String get cancelOrderConfirm => 'هل أنت متأكد من رغبتك في إلغاء هذا الطلب؟';

  @override
  String get previewReceipt => 'معاينة الإيصال';

  @override
  String get purchasePreview => 'معاينة الشراء';

  @override
  String get amountPaid => 'المبلغ المدفوع';

  @override
  String get confirmAndPay => 'تأكيد الدفع واستلام المخزون';

  @override
  String cashRegisterDeductionWarning(Object amount) {
    return 'ملاحظة: سيتم خصم $amount من خزينة النقدية الخاصة بك.';
  }

  @override
  String get items => 'المنتج';

  @override
  String get balanceMismatch =>
      'يجب أن تتطابق الأرصدة تمامًا. يرجى تصحيح الإدخالات.';

  @override
  String get seller => 'بائع';

  @override
  String get editOrder => 'تعديل الطلب';

  @override
  String get addItem => 'إضافة عنصر';

  @override
  String get saveChanges => 'حفظ التغييرات';

  @override
  String get orderUpdated => 'تم تحديث الطلب بنجاح';

  @override
  String get modifyOrder => 'تعديل الطلب';

  @override
  String get phoneNumber => 'رقم الهاتف';

  @override
  String get otp => 'رمز التحقق';

  @override
  String get sendOtp => 'إرسال رمز التحقق';

  @override
  String get invalidPhone => 'رقم جزائري غير صالح (+213...)';

  @override
  String get switchToEmail => 'تسجيل الدخول بالبريد';

  @override
  String get switchToPhone => 'تسجيل الدخول بالهاتف';

  @override
  String get verifyAndLogin => 'تحقق وتسجيل الدخول';

  @override
  String get paySupplier => 'دفع للمورد';

  @override
  String get searchForSupplier => 'البحث عن مورد';

  @override
  String supplierNameLabel(Object name) {
    return 'المورد: $name';
  }

  @override
  String currentSupplierDebt(Object amount) {
    return 'الدين الحالي: $amount';
  }

  @override
  String soldeCaisse(Object amount) {
    return 'رصيد الخزينة: $amount';
  }

  @override
  String get insufficientCashbox => 'رصيد الخزينة غير كافٍ';

  @override
  String supplierCreditWarning(Object amount) {
    return 'تنبيه: الدفع الزائد سيؤدي إلى إنشاء رصيد للمورد بقيمة $amount';
  }

  @override
  String get discrepancyReason =>
      'Discrepancy Reason (Why is there a difference?)';

  @override
  String get confirmWithDifference => 'Confirm with Difference';

  @override
  String get lightMode => 'الوضع الفاتح';

  @override
  String get darkMode => 'الوضع الداكن';

  @override
  String get language => 'اللغة';

  @override
  String get connect => 'Connect';

  @override
  String get add => 'إضافة';

  @override
  String get cancel => 'إلغاء';

  @override
  String get ok => 'حسناً';

  @override
  String get unknown => 'غير معروف';

  @override
  String get closingCashRegister => 'إغلاق الخزينة';

  @override
  String get addExpense => 'إضافة مصاريف';

  @override
  String get expenseName => 'اسم المصاريف (مثلاً: وقود)';

  @override
  String get amountDzd => 'المبلغ (دج)';

  @override
  String errorAddingExpense(Object error) {
    return 'خطأ في إضافة المصاريف: $error';
  }

  @override
  String get cashRegister => 'الخزينة';

  @override
  String get startYourDay => 'ابدأ يومك';

  @override
  String get currentBalance => 'الرصيد الحالي';

  @override
  String get actualCash => 'النقد الفعلي:';

  @override
  String get difference => 'الفرق:';

  @override
  String reasonLabel(Object reason) {
    return 'السبب: $reason';
  }

  @override
  String get registerClosed => 'الخزينة مغلقة';

  @override
  String get inflow => 'وارد';

  @override
  String get outflow => 'صادر';

  @override
  String get transactions => 'المعاملات';

  @override
  String get closeRegisterLong => 'إغلاق الخزينة لهذا اليوم';

  @override
  String get selectLanguage => 'اختر اللغة';

  @override
  String get english => 'الإنجليزية';

  @override
  String get arabic => 'العربية';

  @override
  String get french => 'الفرنسية';

  @override
  String get todaySales => 'مبيعات اليوم';

  @override
  String errorLoadingSales(Object error) {
    return 'خطأ: $error';
  }

  @override
  String get tapForDetails => 'اضغط للتفاصيل';

  @override
  String get unknownCustomer => 'زبون غير معروف';

  @override
  String get unknownProduct => 'منتج غير معروف';

  @override
  String moreItems(Object count) {
    return ' $count أخرى';
  }

  @override
  String get noItems => 'لا توجد عناصر';

  @override
  String totalAmountDzd(Object amount) {
    return 'الإجمالي: $amount دج';
  }

  @override
  String deliveryLabel(Object date) {
    return 'التوصيل: $date';
  }

  @override
  String orderAcceptedMsg(Object date) {
    return 'تم قبول الطلب! التوصيل: $date';
  }

  @override
  String acceptanceFailed(Object error) {
    return 'فشل القبول: $error';
  }

  @override
  String get deliveryConfirmedMsg =>
      '✓ تم تأكيد التوصيل! جاري إنشاء الإيصال...';

  @override
  String deliveryFailed(Object error) {
    return 'فشل التوصيل: $error';
  }

  @override
  String get noAuditLog => 'لم يتم العثور على سجل تدقيق لهذا الطلب بعد.';

  @override
  String get noOrdersMsg =>
      'لا توجد طلبات بعد — ستظهر الطلبات الجديدة هنا فوراً.';

  @override
  String get todaySalesTitle => 'مبيعات اليوم';

  @override
  String get refresh => 'تحديث';

  @override
  String get noSalesToday => 'لا توجد مبيعات اليوم';

  @override
  String get totalRevenue => 'إجمالي الإيرادات';

  @override
  String get vente => 'عملية بيع';

  @override
  String get ventes => 'عمليات بيع';

  @override
  String get directSale => 'بيع مباشر';

  @override
  String get customerInconnu => 'زبون غير معروف';

  @override
  String paye(Object amount) {
    return 'المدفوع: $amount';
  }

  @override
  String get reste => 'المتبقي';

  @override
  String whatsappError(Object error) {
    return 'تعذر فتح واتساب: $error';
  }

  @override
  String get productAlreadyInList => 'المنتج موجود بالفعل في القائمة';

  @override
  String get selectSupplierAndItems => 'يرجى اختيار مورد وإضافة عناصر';

  @override
  String get purchaseCompleted => 'تم الشراء';

  @override
  String purchaseIdLabel(Object id) {
    return 'رقم الشراء: $id';
  }

  @override
  String get supplierLabel => 'المورد:';

  @override
  String totalPurchaseLabel(Object amount) {
    return 'الإجمالي: $amount';
  }

  @override
  String get costTrackingEnabled => 'تم تفعيل تتبع التكلفة';

  @override
  String get inventoryUpdated => 'تم تحديث المخزون';

  @override
  String purchaseReceiptTitle(Object name) {
    return 'إيصال شراء: $name';
  }

  @override
  String get qty => 'الكمية';

  @override
  String get priceDa => 'السعر (دج)';

  @override
  String get discPercent => 'خصم % ';

  @override
  String get expectedBalance => 'الرصيد المتوقع';

  @override
  String get appliedDiscount => 'الخصم المطبق';

  @override
  String get totalBalance => 'إجمالي الرصيد';

  @override
  String get paymentMade => 'المدفوع';

  @override
  String get newBalance => 'الرصيد الجديد';

  @override
  String get footerText => 'شكراً لتعاملكم معنا!';

  @override
  String get thankYou => 'شكراً';

  @override
  String get orderDetails => 'تفاصيل الطلب';

  @override
  String get unitPrice => 'السعر';

  @override
  String get archiveReceipt => 'أرشيف الإيصالات';

  @override
  String get syncStatus => 'حالة المزامنة';

  @override
  String get startingSync => 'بدء المزامنة...';

  @override
  String get syncCycleComplete => 'اكتملت دورة المزامنة';

  @override
  String get syncResetRetry =>
      'تم إعادة تعيين حالة المزامنة. حاول المزامنة مرة أخرى.';

  @override
  String get syncQueueEmpty => 'قائمة انتظار المزامنة فارغة';

  @override
  String get enterNewPassword => 'الرجاء إدخال كلمة مرور جديدة';

  @override
  String get passwordUpdated => 'تم تحديث كلمة المرور بنجاح!';

  @override
  String get resetPassword => 'إعادة تعيين كلمة المرور';

  @override
  String get otpSent => 'تم إرسال رمز التحقق بنجاح';

  @override
  String get insufficientFunds => 'رصيد غير كاف';

  @override
  String get paymentRecordedSharing => 'تم تسجيل الدفع. جارٍ المشاركة...';

  @override
  String get changeLanguage => 'تغيير اللغة';

  @override
  String get close => 'إغلاق';

  @override
  String get home => 'الرئيسية';

  @override
  String errorLoadingHistory(Object error) {
    return 'خطأ في تحميل السجل: $error';
  }

  @override
  String purchaseReceipt(String name) {
    return 'إيصال شراء: $name';
  }

  @override
  String get dbErrorCostTracking =>
      'خطأ في قاعدة البيانات: تتبع التكلفة مفقود. قم بتشغيل إعداد SQL.';

  @override
  String get discountPercentShort => 'خصم %';

  @override
  String get refreshData => 'تحديث البيانات';

  @override
  String pendingOrdersMessage(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count طلب',
      few: '$count طلبات',
      two: 'طلبان',
      one: 'طلب واحد',
      zero: 'لا توجد طلبات',
    );
    return 'لديك $_temp0 معلقة';
  }

  @override
  String get deleteArchive => 'حذف الأرشيف';

  @override
  String get deleteScopePrompt => 'حذف طلب واحد أم كل الطلبات؟';

  @override
  String get singleOrder => 'طلب فردي';

  @override
  String get selectOrderToDelete => 'اختر الطلب للحذف';

  @override
  String get chooseAction => 'اختر إجراء';

  @override
  String get downloadThenDelete => 'تحميل ثم حذف';

  @override
  String get deleteOnly => 'حذف فقط';

  @override
  String get orderDeletedSuccess => 'تم حذف الطلب نهائياً من التخزين المحلي';

  @override
  String deleteOrdersCount(Object count) {
    return 'حذف $count طلبات';
  }

  @override
  String get batchDeletePrompt =>
      'هل تريد تحميل الإيصالات قبل حذف هذه الطلبات من الأرشيف المحلي؟';

  @override
  String get localArchiveCleared => 'تم مسح الأرشيف المحلي نهائياً';

  @override
  String get selectAll => 'تحديد الكل';

  @override
  String get deleteSelected => 'حذف المحدد';

  @override
  String get enterSelectionMode => 'وضع التحديد';

  @override
  String get expectedOn => 'متوقع في';

  @override
  String get products => 'المنتجات';

  @override
  String get viewReceiptPdf => 'عرض الإيصال (PDF)';

  @override
  String get customer => 'العميل';

  @override
  String acceptedExpected(Object date) {
    return 'مقبول - متوقع: $date';
  }

  @override
  String get client => 'العميل';

  @override
  String get clientLabel => 'العميل:';

  @override
  String get telLabel => 'هاتف:';

  @override
  String get addressLabel => 'العنوان:';

  @override
  String get totalPurchase => 'إجمالي الشراء';

  @override
  String get paymentReceipt => 'إيصال دفع';

  @override
  String get purchaseInvoice => 'فاتورة شراء';

  @override
  String get salesInvoice => 'فاتورة مبيعات';

  @override
  String get paymentMethod => 'طريقة الدفع';

  @override
  String get cash => 'نقداً';

  @override
  String get bankTransfer => 'تحويل بنكي';

  @override
  String get check => 'شيك';

  @override
  String get other => 'أخرى';

  @override
  String get addMoney => 'إضافة مبلغ';

  @override
  String get entryReason => 'سبب الإدخال (مثلاً: مبلغ إضافي)';

  @override
  String get transferBtn => 'تحويل';

  @override
  String get transferMoney => 'تحويل مال';

  @override
  String get transferBetweenRegisters => 'تحويل بين الخزن';

  @override
  String get currentRegister => 'الخزينة الحالية';

  @override
  String get selectTargetRegister => 'اختر الخزينة المستهدفة';

  @override
  String get amountToTransfer => 'المبلغ المراد تحويله';

  @override
  String get confirmTransfer => 'تأكيد التحويل';

  @override
  String get transferCompleted => 'تم التحويل بنجاح!';

  @override
  String get insufficientBalance => 'رصيد غير كافٍ';

  @override
  String get selectRegisterFirst => 'اختر خزينة أولاً';

  @override
  String get transferOut => 'تحويل خارج';

  @override
  String get transferIn => 'تحويل داخلي';

  @override
  String transferTo(String name) {
    return 'تحويل إلى $name';
  }

  @override
  String transferFrom(String name) {
    return 'تحويل من $name';
  }

  @override
  String get totalExpenses => 'إجمالي المصاريف';

  @override
  String get expenseDetails => 'تفاصيل المصاريف';

  @override
  String get thisWeek => 'هذا الأسبوع';

  @override
  String get thisMonth => 'هذا الشهر';

  @override
  String get allPeriods => 'الكل';

  @override
  String get today => 'اليوم';

  @override
  String get noExpensesRecorded => 'لا توجد مصاريف مسجلة في هذه الفترة';

  @override
  String get salesVolume => 'حجم المبيعات';

  @override
  String get totalPurchases => 'إجمالي المشتريات';

  @override
  String get fifoProfit => 'الأرباح (FIFO)';

  @override
  String get salesDetails => 'تفاصيل المبيعات';

  @override
  String get purchaseDetails => 'تفاصيل المشتريات';

  @override
  String get noSalesRecorded => 'لا توجد مبيعات مسجلة في هذه الفترة';

  @override
  String get noPurchasesRecorded => 'لا توجد مشتريات مسجلة في هذه الفترة';

  @override
  String get liquidity => 'إجمالي السيولة';

  @override
  String get myRegister => 'سجلي';

  @override
  String get scanQrCode => 'مسح رمز QR';

  @override
  String get noProductFoundForCode => 'لم يتم العثور على منتج لهذا الرمز';

  @override
  String get addToCart => 'أضف إلى السلة';

  @override
  String get scanAnother => 'مسح آخر';

  @override
  String get flashlight => 'الفلاش';

  @override
  String get editProduct => 'تعديل المنتج';

  @override
  String get productNameLabel => 'اسم المنتج *';

  @override
  String get retailSellingPriceLabel => 'سعر البيع بالتجزئة (للوحدة) *';

  @override
  String get wholesaleSellingPriceLabel => 'سعر البيع بالجملة (للكرتون) *';

  @override
  String get piecesPerCartonLabel => 'عدد القطع في الكرتون *';

  @override
  String get categoryOptional => 'الفئة (اختياري)';

  @override
  String get referenceOptional => 'المرجع (اختياري)';

  @override
  String get buyingPriceOptional => 'سعر الشراء (اختياري)';

  @override
  String get initialStockOptional => 'الكمية الأولية في المخزون (اختياري)';

  @override
  String get barcodeOptional => 'الباركود / SKU (اختياري)';

  @override
  String get brandOptional => 'العلامة التجارية (اختياري)';

  @override
  String get updateProduct => 'تحديث المنتج';

  @override
  String get saveProduct => 'حفظ المنتج';

  @override
  String get supplierDebts => 'ديون الموردين';

  @override
  String get customerDebts => 'ديون الزبائن';

  @override
  String get highestDebt => 'أعلى دين';

  @override
  String get lowestDebt => 'أقل دين';

  @override
  String get nameAZ => 'الاسم (أ-ي)';

  @override
  String get searchCustomers => 'البحث عن الزبائن...';

  @override
  String get searchSuppliers => 'البحث عن الموردين...';

  @override
  String get noCustomersWithDebt => 'لا يوجد زبائن لديهم ديون مستحقة';

  @override
  String get noSuppliersWithDebt => 'لا يوجد موردين لديهم ديون مستحقة';

  @override
  String get myTargets => 'أهدافي';

  @override
  String get targetsAndProgress => 'الأهداف والتقدم';

  @override
  String get monthlyRevenueTarget => 'هدف المبيعات الشهري';

  @override
  String get monthlyCollectionsTarget => 'هدف التحصيلات الشهري';

  @override
  String get dailyPaceTarget => 'المعدل اليومي المطلوب';

  @override
  String get todayProgress => 'اليوم';

  @override
  String get pendingSyncLabel => 'في انتظار المزامنة';

  @override
  String get offlineCachedLabel => 'غير متصل (بيانات محفوظة)';

  @override
  String get activeChallenge => 'تحدي نشط';

  @override
  String get aheadOfPace => 'متقدم';

  @override
  String get behindPace => 'يحتاج متابعة';

  @override
  String get remainingToGoal => 'المتبقي للهدف';

  @override
  String daysRemainingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count يوماً متبقياً',
      few: '$count أيام متبقية',
      two: 'يومان متبقيان',
      one: 'يوم واحد متبقٍ',
    );
    return '$_temp0';
  }

  @override
  String get noTargetsAssignedYet =>
      'لم يتم تعيين أي أهداف نشطة من طرف الإدارة بعد.';

  @override
  String get annualBreakdown => 'السجل السنوي';

  @override
  String get todaysCollections => 'تحصيلات اليوم';

  @override
  String get stockAndInventory => 'المخزون والجرد';

  @override
  String get registerOpenLabel => 'مفتوح';

  @override
  String get registerClosedLabel => 'مغلق اليوم';

  @override
  String get goalAchievedLabel => 'تم تحقيق الهدف';

  @override
  String get surplusLabel => 'فائض';

  @override
  String get collectionRemindersToday => 'تذكيرات التحصيل لليوم';

  @override
  String get unassignedLabel => 'غير معينة';

  @override
  String get mineOrdersFilter => 'طلباتي';

  @override
  String get allOrdersFilter => 'الكل';

  @override
  String get tapToViewOrders => 'عرض الطلبات';

  @override
  String get activeShiftLabel => 'الخدمة مفتوحة';

  @override
  String get closedShiftLabel => 'الخدمة مغلقة';

  @override
  String stockAvailableCount(String count) {
    return 'المخزون: $count';
  }

  @override
  String get stockOutOfStock => 'نفذ المخزون';

  @override
  String get stockLowLabel => 'مخزون منخفض';

  @override
  String get stockInStockLabel => 'متوفر';

  @override
  String stockExceedsWarning(String count) {
    return 'يتجاوز المخزون (ناقص $count)';
  }

  @override
  String get turnoverSubtitle => 'الفواتير والطلبات';

  @override
  String get zeroBalanceHint => 'لا توجد عمليات بعد';

  @override
  String get debtSettledPill => 'مسدّد';

  @override
  String get debtDuePill => 'مستحق';

  @override
  String get debtZeroHint => 'الرصيد مسدّد';

  @override
  String get statusConfirmed => 'مؤكدة';

  @override
  String get statusDelivering => 'قيد التوصيل';

  @override
  String get statusCancelled => 'ملغاة';

  @override
  String get driverAssigned => 'تم تعيين السائق';

  @override
  String get detailsPill => 'الكشف';
}
