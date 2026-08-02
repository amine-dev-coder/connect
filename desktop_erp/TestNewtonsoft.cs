using System;
using Newtonsoft.Json;

class Program
{
    static void Main()
    {
        string json = "{\"CreatedAt\": \"2026-07-11T12:43:01.013777+00\"}";
        var obj = JsonConvert.DeserializeAnonymousType(json, new { CreatedAt = default(DateTime) });
        Console.WriteLine($"Parsed DateTime: {obj.CreatedAt}");
        Console.WriteLine($"Kind: {obj.CreatedAt.Kind}");
        Console.WriteLine($"TimeOfDay: {obj.CreatedAt.TimeOfDay}");
        
        string naiveJson = "{\"CreatedAt\": \"2026-07-11T13:30:49.246189\"}";
        var obj2 = JsonConvert.DeserializeAnonymousType(naiveJson, new { CreatedAt = default(DateTime) });
        Console.WriteLine($"Naive DateTime: {obj2.CreatedAt}");
        Console.WriteLine($"Kind: {obj2.CreatedAt.Kind}");
    }
}
