using System;
using System.Collections.Generic;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Models
{
    public static class DriverPermissionKeys
    {
        public const string SalesPos = "sales.pos";
        public const string SalesCustomDiscount = "sales.custom_discount";
        public const string SalesDevis = "sales.devis";
        public const string SalesViewAdminDevis = "sales.view_admin_devis";
        public const string SalesCancelOwn = "sales.cancel_own";
        public const string OrdersManage = "orders.manage";

        public const string PurchasesCreate = "purchases.create";
        public const string PurchasesBonCommande = "purchases.bon_commande";
        public const string SuppliersManage = "suppliers.manage";

        public const string ReturnsClientAvoir = "returns.client_avoir";
        public const string ReturnsSupplierAvoir = "returns.supplier_avoir";

        public const string CustomersManage = "customers.manage";
        public const string DebtsCollectCustomer = "debts.collect_customer";
        public const string DebtsPaySupplier = "debts.pay_supplier";
        public const string DebtsApplyDiscount = "debts.apply_discount";

        public const string ProductsViewBuyingPrice = "products.view_buying_price";

        public const string CashViewBalance = "cash.view_balance";
        public const string CashTransfer = "cash.transfer";
        public const string CashManualEntry = "cash.manual_entry";

        public static readonly string[] AllKeys =
        {
            SalesPos, SalesCustomDiscount, SalesDevis, SalesViewAdminDevis, SalesCancelOwn, OrdersManage,
            PurchasesCreate, PurchasesBonCommande, SuppliersManage,
            ReturnsClientAvoir, ReturnsSupplierAvoir,
            CustomersManage, DebtsCollectCustomer, DebtsPaySupplier, DebtsApplyDiscount,
            ProductsViewBuyingPrice,
            CashViewBalance, CashTransfer, CashManualEntry
        };

        public static Dictionary<string, bool> BuildDefaultDriverPermissions() => new(StringComparer.OrdinalIgnoreCase)
        {
            [SalesPos] = true,
            [SalesCustomDiscount] = true,
            [SalesDevis] = true,
            [SalesViewAdminDevis] = false,
            [SalesCancelOwn] = false,
            [OrdersManage] = true,
            [PurchasesCreate] = true,
            [PurchasesBonCommande] = true,
            [SuppliersManage] = true,
            [ReturnsClientAvoir] = true,
            [ReturnsSupplierAvoir] = true,
            [CustomersManage] = true,
            [DebtsCollectCustomer] = true,
            [DebtsPaySupplier] = true,
            [DebtsApplyDiscount] = true,
            [ProductsViewBuyingPrice] = true,
            [CashViewBalance] = true,
            [CashTransfer] = true,
            [CashManualEntry] = false
        };

        public static Dictionary<string, bool> BuildAdminFullPermissions()
        {
            var dict = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            foreach (var key in AllKeys)
            {
                dict[key] = true;
            }
            return dict;
        }

        public static string FormatPresetLabel(string? preset) => (preset ?? string.Empty).Trim().ToLowerInvariant() switch
        {
            "field_delivery" => "Livreur Terrain",
            "counter_seller" => "Vendeur Comptoir",
            "delegated_manager" => "Gérant Délégué",
            "standard_driver" => "Standard (Défaut)",
            "admin_full" => "Administrateur",
            _ => "Personnalisé"
        };
    }

    public sealed class MyDriverPermissionsResult
    {
        public string UserId { get; set; } = string.Empty;
        public string Role { get; set; } = string.Empty;
        public bool IsAdmin { get; set; }
        public string Preset { get; set; } = "standard_driver";
        public DateTime? UpdatedAt { get; set; }
        public Dictionary<string, bool> Permissions { get; set; } = DriverPermissionKeys.BuildDefaultDriverPermissions();
    }

    public sealed class DriverPermissionSummaryDto
    {
        public Guid DriverId { get; set; }
        public string Name { get; set; } = string.Empty;
        public string Email { get; set; } = string.Empty;
        public string Phone { get; set; } = string.Empty;
        public bool IsActive { get; set; } = true;
        public string Preset { get; set; } = "standard_driver";
        public DateTime? UpdatedAt { get; set; }
        public string? UpdatedByName { get; set; }
        public Dictionary<string, bool> Permissions { get; set; } = DriverPermissionKeys.BuildDefaultDriverPermissions();

        public string PresetLabel => DriverPermissionKeys.FormatPresetLabel(Preset);
        public string ActiveBadgeText => IsActive ? "Actif" : "Désactivé";
        public string PhoneDisplay => string.IsNullOrWhiteSpace(Phone) ? Email : Phone;
        public string UpdatedAtText => UpdatedAt.HasValue
            ? $"MàJ {AlgiersTimeHelper.FormatDateTime(UpdatedAt.Value, "dd/MM/yyyy HH:mm")}"
            : "Défaut initial";
        public string SearchBlob => $"{Name} {Email} {Phone} {PresetLabel}".ToLowerInvariant();
    }

    public sealed class DriverPermissionAuditDto
    {
        public Guid Id { get; set; }
        public Guid DriverId { get; set; }
        public string DriverName { get; set; } = string.Empty;
        public Guid? ChangedBy { get; set; }
        public string ChangedByName { get; set; } = "Système";
        public string? OldPreset { get; set; }
        public string NewPreset { get; set; } = string.Empty;
        public Dictionary<string, bool> OldPermissions { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, bool> NewPermissions { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public string? Reason { get; set; }
        public DateTime ChangedAt { get; set; }

        public string ChangedAtText => AlgiersTimeHelper.FormatDateTime(ChangedAt, "dd/MM/yyyy HH:mm");
        public string PresetTransitionText =>
            string.IsNullOrWhiteSpace(OldPreset)
                ? $"Initialisé -> {DriverPermissionKeys.FormatPresetLabel(NewPreset)}"
                : $"{DriverPermissionKeys.FormatPresetLabel(OldPreset)} -> {DriverPermissionKeys.FormatPresetLabel(NewPreset)}";
        public string ReasonDisplay => string.IsNullOrWhiteSpace(Reason) ? "Aucun motif saisi" : Reason!;
        public string ChangesSummaryText { get; set; } = string.Empty;
    }

    public sealed class DriverPermissionsWorkspaceResult
    {
        public Dictionary<string, bool> Defaults { get; set; } = DriverPermissionKeys.BuildDefaultDriverPermissions();
        public Dictionary<string, Dictionary<string, bool>> Presets { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public List<DriverPermissionSummaryDto> Drivers { get; set; } = new();
        public List<DriverPermissionAuditDto> AuditLogs { get; set; } = new();
    }

    public sealed class UpsertDriverPermissionsResult
    {
        public bool Success { get; set; }
        public Guid DriverId { get; set; }
        public string Preset { get; set; } = "custom";
        public DateTime UpdatedAt { get; set; }
        public Dictionary<string, bool> Permissions { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    }

    public sealed class CatalogDeltaResult
    {
        public DateTime ServerTimestampUtc { get; set; }
        public bool CanViewBuyingPrice { get; set; }
        public List<Product> Items { get; set; } = new();
    }
}
