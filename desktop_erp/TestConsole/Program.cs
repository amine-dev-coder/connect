using System;
using System.Threading.Tasks;
using Microsoft.Extensions.DependencyInjection;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using DotNetEnv;

class Program
{
    static async Task Main(string[] args)
    {
        Console.WriteLine("Starting test...");
        Env.Load("d:\\dev\\my app TEST\\.env");
        var url = Environment.GetEnvironmentVariable("SUPABASE_URL");
        var key = Environment.GetEnvironmentVariable("SUPABASE_ANON_KEY");
        
        var options = new Supabase.SupabaseOptions { AutoRefreshToken = true };
        var client = new Supabase.Client(url, key, options);
        await client.InitializeAsync();
        
        // Login as driver (or we can just skip if we don't have creds)
        // Wait, if we don't have creds, we will get RLS silently failing.
        // Let's just try to insert a transaction to see if it throws or returns empty.
        
        var transaction = new Transaction
        {
            Id = Guid.NewGuid().ToString(),
            Category = "purchase",
            PartyId = Guid.NewGuid().ToString(),
            TotalAmount = 100,
            CreatedBy = Guid.NewGuid().ToString() // fake user
        };
        
        Console.WriteLine("Inserting transaction...");
        try 
        {
            var res = await client.From<Transaction>().Insert(transaction);
            Console.WriteLine($"Transaction inserted. Models count: {res.Models?.Count ?? 0}");
        }
        catch (Exception ex)
        {
            Console.WriteLine($"Transaction insert exception: {ex.Message}");
        }
    }
}
