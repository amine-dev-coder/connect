using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CollectionRemindersViewModel : ObservableObject
    {
        public event EventHandler CloseRequested;

        private readonly ICustomerService _customerService;
        private readonly IDebtService? _debtService;

        public bool AnyPaymentCollected { get; private set; }

        [ObservableProperty]
        private int _currentStep = 0; // 0: List, 1: Selection, 2: Form, 3: Success

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        // --- STEP 0: List ---
        [ObservableProperty]
        private ObservableCollection<CollectionReminderWithCustomer> _scheduledReminders = new();

        [ObservableProperty]
        private decimal _totalToCollect;

        // --- STEP 1: Selection ---
        [ObservableProperty]
        private ObservableCollection<Profile> _availableCustomers = new();

        [ObservableProperty]
        private ObservableCollection<Profile> _filteredAvailableCustomers = new();

        [ObservableProperty]
        private ObservableCollection<Profile> _selectedCustomers = new();

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private string _selectedCustomersSearchQuery = string.Empty;

        [ObservableProperty]
        private ObservableCollection<Profile> _availableDrivers = new();

        // --- STEP 2: Form ---
        [ObservableProperty]
        private ObservableCollection<CustomerReminderForm> _reminderForms = new();

        private readonly SupabaseService _supabaseService;

        public CollectionRemindersViewModel(ICustomerService customerService, SupabaseService supabaseService, IDebtService? debtService = null)
        {
            _customerService = customerService;
            _supabaseService = supabaseService;
            _debtService = debtService;
        }

        public async Task LoadDataAsync()
        {
            AnyPaymentCollected = false;
            await LoadRemindersAsync();
        }

        private async Task LoadRemindersAsync()
        {
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var remindersTask = _supabaseService.Client
                    .From<CollectionReminder>()
                    .Select("id, customer_id, amount, due_date, notes, status, created_at")
                    .Where(x => x.Status == StoreFlow.Desktop.Models.TransactionStatus.Pending)
                    .Get();
                var driversTask = _supabaseService.Client
                    .From<Profile>()
                    .Select("id, name, role")
                    .Filter("role", Postgrest.Constants.Operator.Equals, "driver")
                    .Get();

                await Task.WhenAll(remindersTask, driversTask);

                var reminders = (await remindersTask).Models;
                AvailableDrivers = new ObservableCollection<Profile>((await driversTask).Models);

                var customerMap = new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                var customerIds = reminders
                    .Select(r => r.CustomerId)
                    .Where(id => !string.IsNullOrWhiteSpace(id))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();

                for (int i = 0; i < customerIds.Count; i += 100)
                {
                    var batch = customerIds.Skip(i).Take(100).Cast<object>().ToList();
                    var custResp = await _supabaseService.Client
                        .From<Profile>()
                        .Select("id, name")
                        .Filter("id", Postgrest.Constants.Operator.In, batch)
                        .Get();
                    foreach (var c in custResp.Models)
                    {
                        if (!string.IsNullOrWhiteSpace(c.Id))
                            customerMap[c.Id] = c.Name ?? "Client Inconnu";
                    }
                }

                var joinedReminders = reminders.Select(r => new CollectionReminderWithCustomer
                {
                    Id = r.Id,
                    CustomerId = r.CustomerId,
                    Amount = r.Amount,
                    DueDate = r.DueDate,
                    Notes = r.Notes,
                    Status = r.Status,
                    CreatedAt = r.CreatedAt,
                    CustomerName = !string.IsNullOrWhiteSpace(r.CustomerId) && customerMap.TryGetValue(r.CustomerId, out var cname)
                        ? cname
                        : "Client Inconnu"
                }).OrderBy(x => x.DueDate).ToList();

                ScheduledReminders = new ObservableCollection<CollectionReminderWithCustomer>(joinedReminders);
                TotalToCollect = ScheduledReminders.Sum(x => x.Amount);
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors du chargement des rappels : " + ex.Message;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task NewSchedule()
        {
            SelectedCustomers.Clear();
            SearchQuery = string.Empty;
            SelectedCustomersSearchQuery = string.Empty;
            
            try
            {
                IsLoading = true;
                var allCustomers = await _customerService.GetCustomersAsync();
                
                // Only show customers with debt > 0
                AvailableCustomers = new ObservableCollection<Profile>(allCustomers.Where(c => c.TotalDebt > 0));
                FilterAvailableCustomers();
                
                CurrentStep = 1;
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur : " + ex.Message;
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSearchQueryChanged(string value)
        {
            FilterAvailableCustomers();
        }

        private void FilterAvailableCustomers()
        {
            if (string.IsNullOrWhiteSpace(SearchQuery))
            {
                FilteredAvailableCustomers = new ObservableCollection<Profile>(
                    AvailableCustomers.Where(c => !SelectedCustomers.Contains(c)));
            }
            else
            {
                FilteredAvailableCustomers = new ObservableCollection<Profile>(
                    AvailableCustomers.Where(c => !SelectedCustomers.Contains(c) && 
                        (c.Name?.Contains(SearchQuery, StringComparison.OrdinalIgnoreCase) == true)));
            }
        }

        [RelayCommand]
        private void AddCustomer(Profile customer)
        {
            if (customer != null && !SelectedCustomers.Contains(customer))
            {
                SelectedCustomers.Add(customer);
                FilterAvailableCustomers();
            }
        }

        [RelayCommand]
        private void RemoveCustomer(Profile customer)
        {
            if (customer != null && SelectedCustomers.Contains(customer))
            {
                SelectedCustomers.Remove(customer);
                FilterAvailableCustomers();
            }
        }

        [RelayCommand]
        private void GoToStep2()
        {
            if (SelectedCustomers.Count == 0) return;

            ReminderForms.Clear();
            foreach (var customer in SelectedCustomers)
            {
                ReminderForms.Add(new CustomerReminderForm
                {
                    Customer = customer,
                    Amount = customer.TotalDebt ?? 0m, // default amount = total debt
                    DueDate = DateTime.Today.AddDays(7), // default 1 week
                    Notes = string.Empty
                });
            }

            CurrentStep = 2;
        }

        [RelayCommand]
        private void AddAnotherDate(CustomerReminderForm currentForm)
        {
            if (currentForm == null) return;
            
            var index = ReminderForms.IndexOf(currentForm);
            if (index >= 0)
            {
                // Insert a duplicate form for the same customer just below
                ReminderForms.Insert(index + 1, new CustomerReminderForm
                {
                    Customer = currentForm.Customer,
                    Amount = 0,
                    DueDate = currentForm.DueDate.AddDays(7),
                    Notes = string.Empty
                });
            }
        }

        [RelayCommand]
        private async Task ScheduleReminders()
        {
            // Validate
            foreach (var form in ReminderForms)
            {
                if (form.DueDate.Date < DateTime.Today)
                {
                    ErrorMessage = $"La date pour {form.Customer?.Name} ne peut pas être dans le passé.";
                    return;
                }
                if (form.Amount <= 0)
                {
                    ErrorMessage = $"Le montant pour {form.Customer?.Name} doit être supérieur à 0.";
                    return;
                }
                
                if (form.SelectedDriver == null)
                {
                    ErrorMessage = $"Veuillez assigner un chauffeur pour {form.Customer?.Name}.";
                    return;
                }
            }

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                foreach (var form in ReminderForms)
                {
                    var reminder = new CollectionReminder
                    {
                        CustomerId = form.Customer?.Id,
                        Amount = form.Amount,
                        DueDate = DateTime.SpecifyKind(form.DueDate.Date.AddHours(12), DateTimeKind.Utc),
                        AssignedDriverId = form.SelectedDriver?.Id,
                        Notes = form.Notes,
                        Status = "pending",
                        CreatedAt = DateTime.UtcNow
                    };

                    await _supabaseService.Client.From<CollectionReminder>().Insert(reminder);
                }

                CurrentStep = 3; // Success!
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors de la programmation : " + ex.Message;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task CollectPayment(CollectionReminderWithCustomer reminder)
        {
            if (IsLoading || reminder == null) return;

            var confirm = MessageBox.Show(
                $"Confirmer l'encaissement de {reminder.Amount:N2} DA pour « {reminder.CustomerName} » ?\n" +
                "Cela enregistrera un paiement client dans le grand livre, réduira sa dette et créditera la caisse.",
                "Confirmation d'encaissement",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);

            if (confirm != MessageBoxResult.Yes) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                if (_debtService != null && !string.IsNullOrWhiteSpace(reminder.CustomerId))
                {
                    var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id;
                    if (string.IsNullOrWhiteSpace(currentUserId))
                    {
                        ErrorMessage = "Utilisateur non authentifié. Reconnectez-vous avant d'encaisser.";
                        return;
                    }

                    var note = string.IsNullOrWhiteSpace(reminder.Notes)
                        ? "Recouvrement programmé"
                        : $"Recouvrement : {reminder.Notes}";

                    var (success, message) = await _debtService.ProcessPaymentAllocationAsync(
                        reminder.CustomerId,
                        "customer",
                        reminder.Amount,
                        "Espèces",
                        note,
                        currentUserId);

                    if (!success)
                    {
                        ErrorMessage = message;
                        MessageBox.Show(message, "Erreur d'encaissement", MessageBoxButton.OK, MessageBoxImage.Error);
                        return;
                    }
                }

                // Update reminder status in database after atomic ledger payment succeeds
                await _supabaseService.Client.From<CollectionReminder>()
                    .Where(x => x.Id == reminder.Id)
                    .Set(x => x.Status, "collected")
                    .Set(x => x.CollectedAt, DateTime.UtcNow)
                    .Update();

                AnyPaymentCollected = true;
                await LoadRemindersAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors de l'encaissement : " + ex.Message;
                MessageBox.Show(ErrorMessage, "Erreur d'encaissement", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task CloseModal()
        {
            CurrentStep = 0;
            await LoadRemindersAsync(); // Reload to show newly scheduled reminders
        }
        
        [RelayCommand]
        private void GoBackToStep1()
        {
            CurrentStep = 1;
        }

        [RelayCommand]
        private void CloseMainView()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }
    }

    public partial class CustomerReminderForm : ObservableObject
    {
        [ObservableProperty]
        private Profile _customer;

        [ObservableProperty]
        private decimal _amount;

        [ObservableProperty]
        private DateTime _dueDate;

        [ObservableProperty]
        private string _notes;

        [ObservableProperty]
        private Profile _selectedDriver;
    }
}
