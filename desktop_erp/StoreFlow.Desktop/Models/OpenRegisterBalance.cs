using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("view_open_registers_balances")]
    public class OpenRegisterBalance : BaseModel
    {
        [Column("register_id")]
        public string? RegisterId { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Column("driver_name")]
        public string? DriverName { get; set; }

        [Column("driver_role")]
        public string? DriverRole { get; set; }

        [Column("register_date")]
        public DateTime RegisterDate { get; set; }

        [Column("expected_balance")]
        public decimal ExpectedBalance { get; set; }
    }
}
