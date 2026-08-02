using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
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

        public CollectionRemindersViewModel(ICustomerService customerService, SupabaseService supabaseService)
        {
            _customerService = customerService;
            _supabaseService = supabaseService;
        }

        public async Task LoadDataAsync()
        {
            await LoadRemindersAsync();
        }

        private async Task LoadRemindersAsync()
        {
            try
            {
                IsLoading = true;
                
                // Fetch reminders
                var remindersResponse = await _supabaseService.Client
                    .From<CollectionReminder>()
                    .Where(x => x.Status == "pending")
                    .Get();

                var reminders = remindersResponse.Models;

                // Fetch customers to join
                var customers = await _customerService.GetCustomersAsync();

                // Fetch drivers for Step 2
                var allProfiles = await _customerService.GetCustomersAsync(); // wait, customer service gets all profiles? Let's check GetCustomersAsync.
                // Actually GetCustomersAsync() filters by role == 'customer'. 
                // We need to fetch drivers. _supabaseService.Client.From<Profile>().Where(x => x.Role == "driver" || x.Role == "seller").Get()
                var profilesResponse = await _supabaseService.Client.From<Profile>().Get();
                var drivers = profilesResponse.Models.Where(p => p.Role == "driver" || p.Role == "seller").ToList();
                AvailableDrivers = new ObservableCollection<Profile>(drivers);

                var joinedReminders = reminders.Select(r => 
                {
                    var customer = customers.FirstOrDefault(c => c.Id == r.CustomerId);
                    return new CollectionReminderWithCustomer
                    {
                        Id = r.Id,
                        CustomerId = r.CustomerId,
                        Amount = r.Amount,
                        DueDate = r.DueDate,
                        Notes = r.Notes,
                        Status = r.Status,
                        CreatedAt = r.CreatedAt,
                        CustomerName = customer?.Name ?? "Client Inconnu"
                    };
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
            if (reminder == null) return;

            try
            {
                IsLoading = true;
                
                // Update in database
                await _supabaseService.Client.From<CollectionReminder>()
                    .Where(x => x.Id == reminder.Id)
                    .Set(x => x.Status, "collected")
                    .Set(x => x.CollectedAt, DateTime.UtcNow)
                    .Update();

                // Reload the list
                await LoadRemindersAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors de l'encaissement : " + ex.Message;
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
