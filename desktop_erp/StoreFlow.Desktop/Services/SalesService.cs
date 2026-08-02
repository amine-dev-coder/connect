using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class SalesService : ISalesService
    {
        private readonly SupabaseService _supabaseService;

        public SalesService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<string> CreateSaleAsync(
            Profile customer,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount)
        {
            var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
            var transactionId = Guid.NewGuid().ToString();
            var createdAt = DateTime.UtcNow; // UTC for database

            // 1. Calculate debt before and after
            decimal debtBefore = customer.TotalDebt ?? 0;
            
            // Debt increases when we sell on credit.
            // The total invoice amount increases the debt, the amount paid reduces the addition.
            // So New Debt = Old Debt + (TotalAmount - AmountPaid)
            decimal debtAfter = debtBefore + (totalAmount - amountPaid);

            // 2. Create the Transaction (Sale Header)
            var transaction = new Transaction
            {
                Id = transactionId,
                Category = "sale", // This identifies the transaction as a sale
                PartyId = customer.Id,
                PartyType = "customer",
                TotalAmount = totalAmount,
                AmountPaid = amountPaid,
                DebtBefore = debtBefore,
                DebtAfter = debtAfter,
                CreatedBy = userId,
                DriverId = userId, // StoreFlow convention for direct sales
                Notes = notes,
                PaymentMethod = paymentMethod,
                CreatedAt = createdAt,
                Source = "desktop_sale",
                Discount = discount
            };

            // Insert Transaction. The backend trigger `trg_transactions_debt_update` will automatically
            // update the customer's TotalDebt in the profiles table.
            var txResponse = await _supabaseService.Client.From<Transaction>().Insert(transaction);
            
            // CRITICAL VALIDATION: Ensure the transaction was fully accepted by Supabase and returned.
            if (txResponse.Models == null || txResponse.Models.Count == 0)
            {
                throw new Exception(
                    "Échec critique : La base de données a rejeté la transaction principale.\n\n" +
                    "Causes possibles :\n" +
                    "1. Votre session est expirée (veuillez vous reconnecter).\n" +
                    "2. Vous n'avez pas les permissions nécessaires (Droits RLS bloqués).\n" +
                    "Opération annulée pour garantir l'intégrité des données."
                );
            }

            // 3. Insert Transaction Items
            // This triggers `trg_fifo_sale_insert_action` on the backend to consume `inventory_batches`.
            var insertedTransaction = txResponse.Models.FirstOrDefault();
            foreach (var item in items)
            {
                // Assign the actual inserted transaction ID
                item.TransactionId = insertedTransaction?.Id;
                item.Id = Guid.NewGuid().ToString();
            }

            if (items.Any())
            {
                await _supabaseService.Client.From<TransactionItem>().Insert(items);
            }

            // Unlike Purchases, Sales do NOT update the buying price of products in the catalog.
            // The transaction and items are now complete and FIFO inventory is consumed via backend triggers.

            return transactionId;
        }
    }
}
