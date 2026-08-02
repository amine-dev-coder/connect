using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    /// <summary>
    /// ViewModel de l'historique des Achats.
    /// Hérite intégralement de TransactionsViewModel pour réutiliser la logique de chargement,
    /// de filtrage et de vue détaillée sans aucune duplication de code (MVVM Strict).
    /// </summary>
    public partial class AchatsHistoriqueViewModel : TransactionsViewModel
    {
        public AchatsHistoriqueViewModel(ITransactionService transactionService) 
            : base(transactionService)
        {
        }
    }
}
