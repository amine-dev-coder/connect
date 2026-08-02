using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    /// <summary>
    /// ViewModel de l'historique des Ventes.
    /// Hérite intégralement de TransactionsViewModel pour réutiliser la logique de chargement,
    /// de filtrage et de vue détaillée sans aucune duplication de code (MVVM Strict).
    /// </summary>
    public partial class VentesHistoriqueViewModel : TransactionsViewModel
    {
        public VentesHistoriqueViewModel(ITransactionService transactionService) 
            : base(transactionService)
        {
        }
    }
}
