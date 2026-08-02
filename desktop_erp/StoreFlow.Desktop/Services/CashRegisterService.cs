using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Microsoft.Extensions.Logging;

namespace StoreFlow.Desktop.Services
{
    public class CashRegisterService : ICashRegisterService
    {
        private readonly SupabaseService _supabaseService;
        private readonly ILogger<CashRegisterService> _logger;

        public CashRegisterService(SupabaseService supabaseService, ILogger<CashRegisterService> logger)
        {
            _supabaseService = supabaseService;
            _logger = logger;
        }

        private string CurrentUserId => _supabaseService.Client.Auth.CurrentUser?.Id 
                                        ?? throw new UnauthorizedAccessException("Utilisateur non authentifié.");

        public async Task<IEnumerable<CashRegister>> GetAllRegistersAsync()
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashRegister>()
                    .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();
                    
                var registers = response.Models;

                var openBalances = await _supabaseService.Client.From<OpenRegisterBalance>().Get();
                var openDict = openBalances.Models.ToDictionary(o => o.RegisterId ?? "");

                foreach (var reg in registers)
                {
                    if (!reg.IsClosed && reg.Id != null && openDict.TryGetValue(reg.Id, out var openBal))
                    {
                        reg.CurrentBalance = openBal.ExpectedBalance;
                    }
                }

                await PopulateDriverNamesAsync(registers);
                return registers;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération des caisses");
                throw;
            }
        }

        public async Task<CashRegister?> GetMyOpenRegisterAsync()
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashRegister>()
                    .Where(x => x.DriverId == CurrentUserId)
                    .Where(x => x.IsClosed == false)
                    .Get();
                    
                var register = response.Models.FirstOrDefault();
                if (register != null)
                {
                    await PopulateDriverNamesAsync(new List<CashRegister> { register });
                    
                    var balanceResp = await _supabaseService.Client.Rpc("get_user_cash_balance", new Dictionary<string, object> { { "arg_user_id", CurrentUserId } });
                    if (balanceResp.Content != null && decimal.TryParse(balanceResp.Content.Trim('"'), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out decimal balance))
                    {
                        register.CurrentBalance = balance;
                    }
                }
                return register;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération de la caisse ouverte");
                throw;
            }
        }

        public async Task<(bool Success, string Message)> OpenRegisterAsync(decimal openingBalance)
        {
            try
            {
                // Vérifier si une caisse est déjà ouverte pour l'utilisateur
                var existing = await GetMyOpenRegisterAsync();
                if (existing != null)
                {
                    return (false, "Vous avez déjà une caisse ouverte. Veuillez la clôturer.");
                }

                var register = new CashRegister
                {
                    DriverId = CurrentUserId,
                    Date = DateTime.Today,
                    IsClosed = false,
                    Type = "driver"
                };

                await _supabaseService.Client.From<CashRegister>().Insert(register);
                return (true, "Caisse ouverte avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de l'ouverture de la caisse");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> CloseRegisterAsync(string registerId, decimal actualClosingBalance, string discrepancyReason)
        {
            try
            {
                var response = await _supabaseService.Client.From<CashRegister>().Where(x => x.Id == registerId).Get();
                var register = response.Models.FirstOrDefault();
                
                if (register == null) return (false, "Caisse introuvable.");
                if (register.IsClosed) return (false, "La caisse est déjà clôturée.");

                var discrepancy = actualClosingBalance - register.CurrentBalance;

                if (discrepancy != 0)
                {
                    if (string.IsNullOrWhiteSpace(discrepancyReason))
                    {
                        return (false, "Un écart a été détecté. Vous devez obligatoirement fournir un motif.");
                    }
                    
                    var adjustmentTransaction = new CashTransaction
                    {
                        RegisterId = registerId,
                        Amount = Math.Abs(discrepancy),
                        IsInflow = discrepancy > 0,
                        Title = discrepancy > 0 ? "Ajustement: Excédent (Clôture)" : "Ajustement: Manquant (Clôture)",
                        Category = discrepancy > 0 ? "surplus" : "expense",
                        CreatedAt = DateTime.UtcNow
                    };
                    await _supabaseService.Client.From<CashTransaction>().Insert(adjustmentTransaction);
                }

                // Mise à jour du modèle
                register.IsClosed = true;
                register.ActualClosingBalance = actualClosingBalance;
                register.DiscrepancyReason = discrepancyReason;

                await register.Update<CashRegister>();

                return (true, "Caisse clôturée avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la clôture de la caisse");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> TransferFundsAsync(string sourceRegisterId, string destinationRegisterId, decimal amount, string description)
        {
            try
            {
                if (amount <= 0) return (false, "Le montant doit être supérieur à zéro.");
                if (sourceRegisterId == destinationRegisterId) return (false, "Impossible de transférer vers la même caisse.");

                var parameters = new Dictionary<string, object>
                {
                    { "p_source_register_id", sourceRegisterId },
                    { "p_destination_register_id", destinationRegisterId },
                    { "p_amount", amount },
                    { "p_description", description }
                };

                // L'appel RPC avec SECURITY DEFINER permet d'outrepasser les règles RLS
                // et garantit l'atomicité de la transaction (tout ou rien)
                // Using the updated RPC process_register_closure instead
                var rpcParams = new Dictionary<string, object>
                {
                    { "arg_source_register_id", sourceRegisterId },
                    { "arg_target_register_id", destinationRegisterId },
                    { "arg_expected_balance", amount }, // Expected balance before closure
                    { "arg_actual_balance", amount }, // Actual cash transferred
                    { "arg_discrepancy_reason", description },
                    { "arg_source_title", "Transfert Sortant" },
                    { "arg_target_title", "Transfert Entrant" }
                };
                
                await _supabaseService.Client.Rpc("process_register_closure", rpcParams);

                return (true, "Transfert effectué avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors du transfert de caisse");
                return (false, $"Erreur lors du transfert : {ex.Message}");
            }
        }

        public async Task<IEnumerable<CashTransaction>> GetRegisterTransactionsAsync(string registerId)
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashTransaction>()
                    .Where(x => x.RegisterId == registerId)
                    .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();
                return response.Models;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération des transactions de caisse");
                throw;
            }
        }
        
        public async Task<TreasuryDashboardData> GetTreasuryDashboardAsync()
        {
            try
            {
                var dashboard = new TreasuryDashboardData
                {
                    LastUpdated = DateTime.Now
                };

                // 1. Get Global Liquidity via RPC
                var liquidityResponse = await _supabaseService.Client.Rpc("get_total_liquidity", new Dictionary<string, object>());
                if (liquidityResponse.Content != null && decimal.TryParse(liquidityResponse.Content.Trim('"'), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out decimal totalLiquidity))
                {
                    dashboard.TotalCashAvailable = totalLiquidity;
                }

                // 2. Count Active Registers
                var openRegistersResponse = await _supabaseService.Client
                    .From<OpenRegisterBalance>()
                    .Get();

                if (openRegistersResponse.Models != null)
                {
                    dashboard.ActiveRegistersCount = openRegistersResponse.Models.Count;
                }

                // 3. Get Cash Collected Today (Inflows)
                var today = DateTime.UtcNow.Date;
                var inflowsResponse = await _supabaseService.Client
                    .From<CashTransaction>()
                    .Where(x => x.IsInflow == true)
                    .Where(x => x.CreatedAt >= today)
                    .Get();

                if (inflowsResponse.Models != null && inflowsResponse.Models.Any())
                {
                    dashboard.TotalCollectedToday = inflowsResponse.Models.Sum(x => x.Amount);
                }

                return dashboard;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération des données du Dashboard Trésorerie");
                throw;
            }
        }

        private async Task PopulateDriverNamesAsync(IEnumerable<CashRegister> registers)
        {
            if (registers == null || !registers.Any()) return;

            try
            {
                var driverIds = registers
                    .Where(r => !string.IsNullOrEmpty(r.DriverId))
                    .Select(r => (object)r.DriverId!)
                    .Distinct()
                    .ToList();

                if (!driverIds.Any()) return;

                // Optimisation: On ne récupère que les profils nécessaires
                var profilesResponse = await _supabaseService.Client
                    .From<Profile>()
                    .Filter("id", Postgrest.Constants.Operator.In, driverIds)
                    .Get();
                    
                var profiles = profilesResponse.Models;

                foreach (var register in registers)
                {
                    if (!string.IsNullOrEmpty(register.DriverId))
                    {
                        var profile = profiles.FirstOrDefault(p => p.Id == register.DriverId);
                        register.DriverName = profile?.Name ?? "Inconnu";
                    }
                }
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors du mapping des noms de caissiers");
                // On ne lève pas d'exception pour ne pas crasher l'affichage si un profil manque
            }
        }
    }
}
