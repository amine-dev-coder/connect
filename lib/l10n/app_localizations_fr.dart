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
  String get total => 'TOTAL:';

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
  String get todaysCash => 'Encaisse du jour';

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
  String get previousDebt => 'Dette précédente :';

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
  String get openingBalance => 'Solde d\'ouverture';

  @override
  String get amount => 'Montant';

  @override
  String get confirm => 'Confirmer';

  @override
  String get initialCashPrompt =>
      'Veuillez entrer le montant en espèces pris au magasin ce matin.';

  @override
  String get foodAllowanceDeduction =>
      '* Une déduction de 250 DZD sera appliquée pour vos frais de repas.';

  @override
  String get supplier => 'Fournisseur';

  @override
  String get newPurchase => 'Nouvel Achat';

  @override
  String priceChangedWarning(Object newPrice, Object oldPrice) {
    return 'Prix changé de $oldPrice à $newPrice. Intentionnel ?';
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
  String createSupplier(Object name) {
    return 'Créer fournisseur : $name';
  }

  @override
  String itemsCount(Object count) {
    return '$count articles';
  }

  @override
  String get searchSupplier => 'Rechercher fournisseur';

  @override
  String lastPrice(Object price) {
    return 'Dernier : $price';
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
  String get items => 'Articles';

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
  String get verifyAndLogin => 'Vérifier & Connexion';
}
