// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get appTitle => 'StoreFlow';

  @override
  String get categories => 'Catégories';

  @override
  String get selectCategory => 'Choisir une catégorie';

  @override
  String get loading => 'Chargement...';

  @override
  String get error => 'Erreur';

  @override
  String get retry => 'Réessayer';

  @override
  String get noCategories => 'Aucune catégorie disponible';

  @override
  String get login => 'Connexion';

  @override
  String get email => 'Email';

  @override
  String get password => 'Mot de passe';

  @override
  String get logout => 'Déconnexion';

  @override
  String get errorLoadingCategories => 'Échec du chargement des catégories';

  @override
  String get searchProduct => 'Rechercher un produit...';

  @override
  String get searchProductHint => 'Rechercher par nom, marque ou réf';

  @override
  String get byCategory => 'Par Catégorie';

  @override
  String get byBrand => 'Par Marque';

  @override
  String get noProducts => 'Aucun produit trouvé';

  @override
  String coulissage(Object count) {
    return 'Coulissage: $count';
  }

  @override
  String retailPrice(Object price) {
    return 'Prix détail: $price';
  }

  @override
  String wholesalePrice(Object price) {
    return 'Prix gros: $price';
  }

  @override
  String get quantity => 'La quantité';

  @override
  String bestPriceAlert(Object count) {
    return 'Meilleur: achetez $count+ pour un meilleur prix!';
  }

  @override
  String get total => 'Total';

  @override
  String get cart => 'Panier';

  @override
  String get clearCart => 'Vider le panier';

  @override
  String get clearCartConfirm =>
      'Êtes-vous sûr de vouloir supprimer tous les éléments?';

  @override
  String get no => 'NON';

  @override
  String get yes => 'OUI';

  @override
  String get cartEmpty => 'Le panier est vide';

  @override
  String cartonUnitFormat(Object cartons, Object units) {
    return '$cartons Carton + $units Pièce';
  }

  @override
  String get confirmOrder => 'Confirmer la commande';

  @override
  String get whatsappGreeting => 'Bonjour, j\'ai une nouvelle commande :\n\n';

  @override
  String whatsappQuantity(Object qty) {
    return '  Quantité : $qty\n';
  }

  @override
  String whatsappPrice(Object price) {
    return '  Prix : $price\n\n';
  }

  @override
  String whatsappTotal(Object total) {
    return 'Montant Total : $total DZD\n';
  }

  @override
  String get whatsappThanks => 'Merci !';

  @override
  String get signup => 'S\'inscrire';

  @override
  String get signupSuccess =>
      'Compte créé ! Vérifiez votre e-mail pour confirmer l\'inscription.';

  @override
  String get newAccount => 'Créer un nouveau compte';

  @override
  String get forgotPassword => 'Mot de passe oublié ?';

  @override
  String get resetEmailSent => 'E-mail de réinitialisation envoyé !';

  @override
  String get enterEmail => 'Veuillez entrer votre e-mail';

  @override
  String get fullName => 'Nom Complet';

  @override
  String get confirmPassword => 'Confirmer le mot de passe';

  @override
  String get whatsappNumber => 'Numéro WhatsApp';

  @override
  String get passwordsDoNotMatch => 'Les mots de passe ne correspondent pas';

  @override
  String get registrationSuccess =>
      'Inscription réussie ! Veuillez vous connecter.';

  @override
  String get customerDashboard => 'Tableau de Bord Client';

  @override
  String get driverDashboard => 'Tableau de bord Vendeur';

  @override
  String get adminDashboard => 'Tableau de Bord Admin';

  @override
  String get totalSpent => 'Montant Total Dépensé';

  @override
  String get debt => 'Dette';

  @override
  String get personalInformation => 'Informations Personnelles';

  @override
  String get currentOrders => 'Commandes Actuelles';

  @override
  String get goToProducts => 'Voir les Produits';

  @override
  String get contactUs => 'Contactez-nous';

  @override
  String get orderId => 'ID Commande';

  @override
  String get status => 'Statut';

  @override
  String get pending => 'En attente';

  @override
  String get shipped => 'En cours d\'expédition';

  @override
  String get delivered => 'Livré';

  @override
  String get cancelled => 'Annulé';

  @override
  String get assignedOrders => 'Commandes Assignées';

  @override
  String get confirmDelivery => 'Confirmer la Livraison';

  @override
  String get deleteAll => 'Tout supprimer';

  @override
  String get paidAmount => 'Montant Payé';

  @override
  String get location => 'Localisation (Ville/Adresse)';

  @override
  String get address => 'Adresse';

  @override
  String get contactStore => 'Contacter WhatsApp Boutique';

  @override
  String get save => 'Enregistrer';

  @override
  String get deliveryDate => 'Date de Livraison';

  @override
  String get customersList => 'Liste des Clients';

  @override
  String get assignDriver => 'Assigner un Vendeur';

  @override
  String get editData => 'Modifier Info';

  @override
  String get currency => 'DA';

  @override
  String get lastOrder => 'Dernière Commande';

  @override
  String get todaysCash => 'CA du jour';

  @override
  String get toDeliver => 'À Livrer';

  @override
  String get paidInFull => 'Payé Intégralement';

  @override
  String get paidInFullSubtitle => 'Tout Payé';

  @override
  String get paidNothing => 'Rien Payé';

  @override
  String get paidNothingSubtitle => 'Aucun Paiement';

  @override
  String get viewDeliveryArchive => 'Voir l\'Historique de Livraison';

  @override
  String warningRole(Object role) {
    return 'Attention : Votre rôle est \"$role\". Vous devez être \"vendeur\" pour voir et accepter de nouvelles commandes.';
  }

  @override
  String get noAssignedOrders => 'Aucune commande assignée';

  @override
  String get newDirectSale => 'Nouvelle Vente Directe';

  @override
  String get completeSale => 'Vente Complète';

  @override
  String get walkInCustomer => 'Client de Passage';

  @override
  String get enterCustomerDetails => 'Entrez les Détails du Client (Optionnel)';

  @override
  String get allOrders => 'Toutes les Commandes';

  @override
  String get name => 'Nom';

  @override
  String get phone => 'Téléphone';

  @override
  String get acceptOrderTitle => 'Accepter la commande ?';

  @override
  String get newOrderAmount => 'Montant de la commande :';

  @override
  String get previousDebt => 'Dette précédente';

  @override
  String get totalDue => 'Total à payer';

  @override
  String get confirmAcceptance => 'Confirmer l\'acceptation';

  @override
  String get discountAmount => 'Montant de la remise';

  @override
  String get netToPay => 'Net à payer :';

  @override
  String get payDebtOnly => 'Payer la dette uniquement';

  @override
  String get searchCustomerDebt => 'Rechercher un client avec une dette';

  @override
  String customerName(Object name) {
    return 'Client : $name';
  }

  @override
  String currentDebt(Object amount) {
    return 'Dette actuelle : $amount';
  }

  @override
  String amountReceived(Object currency) {
    return 'Montant reçu ($currency)';
  }

  @override
  String get confirmAndPrint => 'Confirmer et Imprimer';

  @override
  String get viewAndAccept => 'Voir et Accepter';

  @override
  String get noCustomerLinked => 'Aucun client lié';

  @override
  String get invalidAmount => 'Montant invalide';

  @override
  String get discount => 'Remise';

  @override
  String get noArchivedDeliveries => 'Aucune livraison archivée trouvée.';

  @override
  String get collected => 'Collecté';

  @override
  String deliveredOn(Object date) {
    return 'Livré : $date';
  }

  @override
  String get deliveryArchive => 'Archives de livraison';

  @override
  String get debtorsList => 'Liste des débiteurs';

  @override
  String get noDebtorsFound => 'Aucun débiteur trouvé.';

  @override
  String get noActiveOrders => 'Aucune commande en cours';

  @override
  String get amount => 'Montant';

  @override
  String get confirm => 'Confirmer';

  @override
  String get supplier => 'Fournisseur';

  @override
  String get newPurchase => 'Nouvel Achat';

  @override
  String priceChangedWarning(String old, String newPrice) {
    return 'Prix changé ! ($old -> $newPrice)';
  }

  @override
  String get addNewProduct => 'Ajouter un produit';

  @override
  String get confirmPurchase => 'Confirmer l\'achat';

  @override
  String get purchaseSaved => 'Achat enregistré avec succès !';

  @override
  String get selectSupplier => 'Sélectionner un fournisseur';

  @override
  String createSupplier(String name) {
    return 'Créer \'$name\'';
  }

  @override
  String itemsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Articles',
      one: '1 Article',
      zero: 'Aucun article',
    );
    return '$_temp0';
  }

  @override
  String get searchSupplier => 'Rechercher un fournisseur';

  @override
  String lastPrice(String price) {
    return 'Dernier: $price';
  }

  @override
  String get orderDate => 'Date Commande';

  @override
  String get cancelOrder => 'Annuler la commande';

  @override
  String get cancelOrderConfirm =>
      'Êtes-vous sûr de vouloir annuler cette commande ?';

  @override
  String get previewReceipt => 'Aperçu du reçu';

  @override
  String get purchasePreview => 'Aperçu de l\'achat';

  @override
  String get amountPaid => 'Montant Payé';

  @override
  String get confirmAndPay => 'Confirmer le paiement et recevoir le stock';

  @override
  String cashRegisterDeductionWarning(Object amount) {
    return 'Note : $amount sera déduit de votre caisse.';
  }

  @override
  String get items => 'Article';

  @override
  String get balanceMismatch =>
      'Les soldes doivent correspondre exactement. Veuillez corriger.';

  @override
  String get seller => 'Vendeur';

  @override
  String get editOrder => 'Modifier la commande';

  @override
  String get addItem => 'Ajouter un article';

  @override
  String get saveChanges => 'Enregistrer les modifications';

  @override
  String get orderUpdated => 'Commande mise à jour avec succès';

  @override
  String get modifyOrder => 'Modifier la commande';

  @override
  String get phoneNumber => 'Numéro de téléphone';

  @override
  String get otp => 'Code OTP';

  @override
  String get sendOtp => 'Envoyer le code';

  @override
  String get invalidPhone => 'Format algérien invalide (+213...)';

  @override
  String get switchToEmail => 'Se connecter avec Email';

  @override
  String get switchToPhone => 'Se connecter avec Téléphone';

  @override
  String get verifyAndLogin => 'Vérifier et se connecter';

  @override
  String get paySupplier => 'Payer Fournisseur';

  @override
  String get searchForSupplier => 'Rechercher un fournisseur';

  @override
  String supplierNameLabel(Object name) {
    return 'Fournisseur: $name';
  }

  @override
  String currentSupplierDebt(Object amount) {
    return 'Dette Actuelle: $amount';
  }

  @override
  String soldeCaisse(Object amount) {
    return 'Solde Caisse: $amount';
  }

  @override
  String get insufficientCashbox => 'Solde caisse insuffisant';

  @override
  String supplierCreditWarning(Object amount) {
    return 'Attention: Un trop-perçu créera un crédit de $amount';
  }

  @override
  String get discrepancyReason =>
      'Raison de l\'écart (Pourquoi y a-t-il un écart ?)';

  @override
  String get confirmWithDifference => 'Confirmer avec écart';

  @override
  String get lightMode => 'Mode Clair';

  @override
  String get darkMode => 'Mode Sombre';

  @override
  String get language => 'Langue';

  @override
  String get connect => 'Connect';

  @override
  String get add => 'Ajouter';

  @override
  String get cancel => 'Annuler';

  @override
  String get ok => 'OK';

  @override
  String get unknown => 'Inconnu';

  @override
  String get closingCashRegister => 'Fermeture de la caisse';

  @override
  String get addExpense => 'Ajouter une dépense';

  @override
  String get expenseName => 'Nom de la dépense (ex: Carburant)';

  @override
  String get amountDzd => 'Montant (DZD)';

  @override
  String errorAddingExpense(Object error) {
    return 'Erreur lors de l\'ajout de la dépense : $error';
  }

  @override
  String get cashRegister => 'Caisse';

  @override
  String get startYourDay => 'Commencez votre journée';

  @override
  String get currentBalance => 'Solde Actuel';

  @override
  String get actualCash => 'Espèces Réelles :';

  @override
  String get difference => 'Différence :';

  @override
  String reasonLabel(Object reason) {
    return 'Raison : $reason';
  }

  @override
  String get registerClosed => 'CAISSE FERMÉE';

  @override
  String get inflow => 'Entrée';

  @override
  String get outflow => 'Sortie';

  @override
  String get transactions => 'Transactions';

  @override
  String get closeRegisterLong => 'FERMER LA CAISSE POUR AUJOURD\'HUI';

  @override
  String get selectLanguage => 'Choisir la langue';

  @override
  String get english => 'Anglais';

  @override
  String get arabic => 'Arabe';

  @override
  String get french => 'Français';

  @override
  String get todaySales => 'Ventes d\'Aujourd\'hui';

  @override
  String errorLoadingSales(Object error) {
    return 'Erreur : $error';
  }

  @override
  String get tapForDetails => 'Appuyez pour les détails';

  @override
  String get unknownCustomer => 'Client Inconnu';

  @override
  String get unknownProduct => 'Produit Inconnu';

  @override
  String moreItems(Object count) {
    return ' $count de plus';
  }

  @override
  String get noItems => 'Aucun article';

  @override
  String totalAmountDzd(Object amount) {
    return 'Total : $amount DZD';
  }

  @override
  String deliveryLabel(Object date) {
    return 'Livraison : $date';
  }

  @override
  String orderAcceptedMsg(Object date) {
    return 'Commande acceptée ! Livraison : $date';
  }

  @override
  String acceptanceFailed(Object error) {
    return 'Échec de l\'acceptation : $error';
  }

  @override
  String get deliveryConfirmedMsg =>
      '✓ Livraison confirmée ! Génération du reçu...';

  @override
  String deliveryFailed(Object error) {
    return 'Échec de la livraison : $error';
  }

  @override
  String get noAuditLog => 'Aucun journal d\'audit trouvé pour cette commande.';

  @override
  String get noOrdersMsg =>
      'Pas encore de commandes — vous verrez les nouvelles commandes ici instantanément.';

  @override
  String get todaySalesTitle => 'Ventes d\'Aujourd\'hui';

  @override
  String get refresh => 'Actualiser';

  @override
  String get noSalesToday => 'Aucune vente aujourd\'hui';

  @override
  String get totalRevenue => 'Revenu Total';

  @override
  String get vente => 'vente';

  @override
  String get ventes => 'ventes';

  @override
  String get directSale => 'Vente Directe';

  @override
  String get customerInconnu => 'Client Inconnu';

  @override
  String paye(Object amount) {
    return 'Payé : $amount';
  }

  @override
  String get reste => 'Reste';

  @override
  String whatsappError(Object error) {
    return 'Impossible d\'ouvrir WhatsApp : $error';
  }

  @override
  String get productAlreadyInList => 'Produit déjà dans la liste';

  @override
  String get selectSupplierAndItems =>
      'Veuillez sélectionner un fournisseur et ajouter des articles';

  @override
  String get purchaseCompleted => 'Achat terminé';

  @override
  String purchaseIdLabel(Object id) {
    return 'ID Achat : $id';
  }

  @override
  String get supplierLabel => 'Fournisseur :';

  @override
  String totalPurchaseLabel(Object amount) {
    return 'Total : $amount';
  }

  @override
  String get costTrackingEnabled => 'Suivi des coûts activé';

  @override
  String get inventoryUpdated => 'Inventaire mis à jour';

  @override
  String purchaseReceiptTitle(Object name) {
    return 'Reçu d\'Achat : $name';
  }

  @override
  String get qty => 'Qte';

  @override
  String get priceDa => 'Prix (DA)';

  @override
  String get discPercent => 'Rem %';

  @override
  String get expectedBalance => 'Solde attendu';

  @override
  String get appliedDiscount => 'Remise appliquée';

  @override
  String get totalBalance => 'Solde Total';

  @override
  String get paymentMade => 'Versement';

  @override
  String get newBalance => 'Nouveau Solde';

  @override
  String get footerText => 'Merci de votre confiance !';

  @override
  String get thankYou => 'Merci';

  @override
  String get orderDetails => 'Détails de la commande';

  @override
  String get unitPrice => 'Prix Unit';

  @override
  String get archiveReceipt => 'ARCHIVE RECU';

  @override
  String get syncStatus => 'État de la synchronisation';

  @override
  String get startingSync => 'Démarrage de la synchronisation...';

  @override
  String get syncCycleComplete => 'Cycle de synchronisation terminé';

  @override
  String get syncResetRetry =>
      'État de synchronisation réinitialisé. Réessayez.';

  @override
  String get syncQueueEmpty => 'La file d\'attente de synchronisation est vide';

  @override
  String get enterNewPassword => 'Veuillez entrer un nouveau mot de passe';

  @override
  String get passwordUpdated => 'Mot de passe mis à jour avec succès !';

  @override
  String get resetPassword => 'Réinitialiser le mot de passe';

  @override
  String get otpSent => 'OTP envoyé avec succès';

  @override
  String get insufficientFunds => 'Fonds insuffisants';

  @override
  String get paymentRecordedSharing => 'Paiement enregistré. Partage...';

  @override
  String get changeLanguage => 'Changer la langue';

  @override
  String get close => 'Fermer';

  @override
  String get home => 'Accueil';

  @override
  String errorLoadingHistory(Object error) {
    return 'Erreur lors du chargement de l\'historique : $error';
  }

  @override
  String purchaseReceipt(String name) {
    return 'Reçu d\'achat : $name';
  }

  @override
  String get dbErrorCostTracking =>
      'Erreur DB : Suivi des coûts manquant. Exécutez la configuration SQL.';

  @override
  String get discountPercentShort => 'Rem %';

  @override
  String get refreshData => 'Actualiser les données';

  @override
  String pendingOrdersMessage(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count commandes',
      one: '1 commande',
      zero: 'aucune commande',
    );
    return 'Vous avez $_temp0 en attente';
  }

  @override
  String get deleteArchive => 'Supprimer l\'archive';

  @override
  String get deleteScopePrompt =>
      'Supprimer une commande ou toutes les commandes ?';

  @override
  String get singleOrder => 'Commande unique';

  @override
  String get selectOrderToDelete => 'Sélectionner la commande à supprimer';

  @override
  String get chooseAction => 'Choisir une action';

  @override
  String get downloadThenDelete => 'Télécharger puis supprimer';

  @override
  String get deleteOnly => 'Supprimer uniquement';

  @override
  String get orderDeletedSuccess =>
      'Commande supprimée définitivement du stockage local';

  @override
  String deleteOrdersCount(Object count) {
    return 'Supprimer $count commandes';
  }

  @override
  String get batchDeletePrompt =>
      'Voulez-vous télécharger les reçus avant de supprimer ces commandes de l\'archive locale ?';

  @override
  String get localArchiveCleared => 'Archive locale vidée définitivement';

  @override
  String get selectAll => 'Tout sélectionner';

  @override
  String get deleteSelected => 'Supprimer la sélection';

  @override
  String get enterSelectionMode => 'Mode sélection';

  @override
  String get expectedOn => 'Prévue le';

  @override
  String get products => 'Produits';

  @override
  String get viewReceiptPdf => 'Voir le Reçu (PDF)';

  @override
  String get customer => 'Client';

  @override
  String acceptedExpected(Object date) {
    return 'Acceptée - Prévue : $date';
  }

  @override
  String get client => 'Client';

  @override
  String get clientLabel => 'Client :';

  @override
  String get telLabel => 'Tél :';

  @override
  String get addressLabel => 'Adresse :';

  @override
  String get totalPurchase => 'Total Achat';

  @override
  String get paymentReceipt => 'Reçu de Paiement';

  @override
  String get purchaseInvoice => 'Bon de Réception';

  @override
  String get salesInvoice => 'Facture de vente';

  @override
  String get paymentMethod => 'Mode de Paiement';

  @override
  String get cash => 'Espèces';

  @override
  String get bankTransfer => 'Virement';

  @override
  String get check => 'Chèque';

  @override
  String get other => 'Autre';

  @override
  String get addMoney => 'Ajouter de l\'argent';

  @override
  String get entryReason => 'Raison de l\'entrée (ex: Argent trouvé)';

  @override
  String get transferBtn => 'Transfert';

  @override
  String get transferMoney => 'Transférer de l\'argent';

  @override
  String get transferBetweenRegisters => 'Transfert entre caisses';

  @override
  String get currentRegister => 'Caisse actuelle';

  @override
  String get selectTargetRegister => 'Sélectionner la caisse cible';

  @override
  String get amountToTransfer => 'Montant à transférer';

  @override
  String get confirmTransfer => 'Confirmer le transfert';

  @override
  String get transferCompleted => 'Transfert effectué avec succès!';

  @override
  String get insufficientBalance => 'Solde insuffisant';

  @override
  String get selectRegisterFirst => 'Sélectionnez d\'abord une caisse';

  @override
  String get transferOut => 'Transfert sortant';

  @override
  String get transferIn => 'Transfert entrant';

  @override
  String transferTo(String name) {
    return 'Transfert vers $name';
  }

  @override
  String transferFrom(String name) {
    return 'Transfert depuis $name';
  }

  @override
  String get totalExpenses => 'Total des dépenses';

  @override
  String get expenseDetails => 'Détails des dépenses';

  @override
  String get thisWeek => 'Cette semaine';

  @override
  String get thisMonth => 'Ce mois-ci';

  @override
  String get allPeriods => 'Tout';

  @override
  String get today => 'Aujourd\'hui';

  @override
  String get noExpensesRecorded => 'Aucune dépense enregistrée';

  @override
  String get salesVolume => 'Volume Ventes';

  @override
  String get totalPurchases => 'Total Achats';

  @override
  String get fifoProfit => 'Profit (FIFO)';

  @override
  String get salesDetails => 'Détails des Ventes';

  @override
  String get purchaseDetails => 'Détails des Achats';

  @override
  String get noSalesRecorded => 'Aucune vente enregistrée pour cette période';

  @override
  String get noPurchasesRecorded => 'Aucun achat enregistré pour cette période';

  @override
  String get liquidity => 'Liquidité Totale';

  @override
  String get myRegister => 'Mon Registre';

  @override
  String get scanQrCode => 'Scanner QR Code';

  @override
  String get noProductFoundForCode => 'Aucun produit trouvé pour ce code';

  @override
  String get addToCart => 'Ajouter au panier';

  @override
  String get scanAnother => 'Scanner un autre';

  @override
  String get flashlight => 'Lampe torche';

  @override
  String get editProduct => 'Modifier le produit';

  @override
  String get productNameLabel => 'Nom du produit *';

  @override
  String get retailSellingPriceLabel => 'Prix de vente détail (Par unité) *';

  @override
  String get wholesaleSellingPriceLabel => 'Prix de vente gros (Par carton) *';

  @override
  String get piecesPerCartonLabel => 'Pièces par carton *';

  @override
  String get categoryOptional => 'Catégorie (Optionnel)';

  @override
  String get referenceOptional => 'Référence (Optionnel)';

  @override
  String get buyingPriceOptional => 'Prix d\'achat (Optionnel)';

  @override
  String get initialStockOptional => 'Quantité en stock initial (Optionnel)';

  @override
  String get barcodeOptional => 'Code-barres / SKU (Optionnel)';

  @override
  String get brandOptional => 'Marque (Optionnel)';

  @override
  String get updateProduct => 'Mettre à jour le produit';

  @override
  String get saveProduct => 'Enregistrer le produit';

  @override
  String get supplierDebts => 'Dettes fournisseurs';

  @override
  String get customerDebts => 'Dettes clients';

  @override
  String get highestDebt => 'Dette la plus élevée';

  @override
  String get lowestDebt => 'Dette la plus basse';

  @override
  String get nameAZ => 'Nom (A-Z)';

  @override
  String get searchCustomers => 'Rechercher des clients...';

  @override
  String get searchSuppliers => 'Rechercher des fournisseurs...';

  @override
  String get noCustomersWithDebt => 'Aucun client avec des dettes impayées';

  @override
  String get noSuppliersWithDebt =>
      'Aucun fournisseur avec des dettes impayées';

  @override
  String get myTargets => 'Mes Objectifs';

  @override
  String get targetsAndProgress => 'Objectifs & Progression';

  @override
  String get monthlyRevenueTarget => 'Objectif CA du mois';

  @override
  String get monthlyCollectionsTarget => 'Objectif Encaissements';

  @override
  String get dailyPaceTarget => 'Cadence conseillée / jour';

  @override
  String get todayProgress => 'Aujourd\'hui';

  @override
  String get pendingSyncLabel => 'En attente de synchro';

  @override
  String get offlineCachedLabel => 'Hors-ligne (données en cache)';

  @override
  String get activeChallenge => 'Défi en cours';

  @override
  String get aheadOfPace => 'En avance';

  @override
  String get behindPace => 'À rattraper';

  @override
  String get remainingToGoal => 'Reste à atteindre';

  @override
  String daysRemainingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count jours restants',
      one: '1 jour restant',
    );
    return '$_temp0';
  }

  @override
  String get noTargetsAssignedYet =>
      'Aucun objectif actif n\'a encore été assigné par l\'administration.';

  @override
  String get annualBreakdown => 'Historique Annuel';

  @override
  String get todaysCollections => 'Encaissements jour';

  @override
  String get stockAndInventory => 'Stock & Inventaire';

  @override
  String get registerOpenLabel => 'Ouverte';

  @override
  String get registerClosedLabel => 'Fermée aujourd\'hui';

  @override
  String get goalAchievedLabel => 'Objectif atteint';

  @override
  String get surplusLabel => 'Dépassement';

  @override
  String get collectionRemindersToday => 'Rappels de recouvrement du jour';

  @override
  String get unassignedLabel => 'Non assignée';

  @override
  String get mineOrdersFilter => 'Mes commandes';

  @override
  String get allOrdersFilter => 'Toutes';

  @override
  String get tapToViewOrders => 'Voir les commandes';

  @override
  String get activeShiftLabel => 'Service ouvert';

  @override
  String get closedShiftLabel => 'Service clôturé';

  @override
  String stockAvailableCount(String count) {
    return 'Stock : $count';
  }

  @override
  String get stockOutOfStock => 'Rupture';

  @override
  String get stockLowLabel => 'Stock faible';

  @override
  String get stockInStockLabel => 'En stock';

  @override
  String stockExceedsWarning(String count) {
    return 'Dépasse le stock (manque $count)';
  }

  @override
  String get turnoverSubtitle => 'Factures & commandes';

  @override
  String get zeroBalanceHint => 'Aucune opération';

  @override
  String get debtSettledPill => 'Réglé';

  @override
  String get debtDuePill => 'À régler';

  @override
  String get debtZeroHint => 'Solde à jour';

  @override
  String get statusConfirmed => 'Confirmée';

  @override
  String get statusDelivering => 'En livraison';

  @override
  String get statusCancelled => 'Annulée';

  @override
  String get driverAssigned => 'Livreur assigné';

  @override
  String get detailsPill => 'Relevé';
}
