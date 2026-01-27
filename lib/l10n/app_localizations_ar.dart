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
  String get total => 'المجموع:';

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
  String get previousDebt => 'الدين السابق:';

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
  String get openingBalance => 'رصيد الافتتاح';

  @override
  String get amount => 'المبلغ';

  @override
  String get confirm => 'تأكيد';

  @override
  String get initialCashPrompt =>
      'يرجى إدخال المبلغ النقدي المأخوذ من المحل هذا الصباح.';

  @override
  String get foodAllowanceDeduction =>
      '* سيتم خصم 250 دج تلقائيًا كمصاريف غداء لليوم.';

  @override
  String get supplier => 'المورد';

  @override
  String get newPurchase => 'شراء جديد';

  @override
  String priceChangedWarning(Object newPrice, Object oldPrice) {
    return 'تغير السعر من $oldPrice إلى $newPrice. مقصود؟';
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
  String createSupplier(Object name) {
    return 'إنشاء مورد جديد: $name';
  }

  @override
  String itemsCount(Object count) {
    return '$count عناصر';
  }

  @override
  String get searchSupplier => 'بحث عن مورد';

  @override
  String lastPrice(Object price) {
    return 'آخر سعر: $price';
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
  String get items => 'العناصر';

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
}
