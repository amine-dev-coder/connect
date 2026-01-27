-- 1. Ensure Profiles table exists
CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID REFERENCES auth.users ON DELETE CASCADE PRIMARY KEY,
    name TEXT NOT NULL,
    email TEXT NOT NULL,
    phone TEXT,
    role TEXT DEFAULT 'customer' CHECK (role IN ('customer', 'driver', 'admin')),
    created_at TIMESTAMPTZ DEFAULT NOW(),
    address TEXT
);

-- 2. Ensure Orders table exists
CREATE TABLE IF NOT EXISTS public.orders (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    customer_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE NOT NULL,
    driver_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    total_amount NUMERIC NOT NULL,
    paid_amount NUMERIC DEFAULT 0,
    status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'shipped', 'delivered', 'cancelled')),
    created_at TIMESTAMPTZ DEFAULT NOW(),
    delivered_at TIMESTAMPTZ,
    delivered_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    items JSONB DEFAULT '[]'::jsonb
);

-- 3. IMPORTANT: Add columns if they don't exist
DO $$ 
BEGIN 
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name='profiles' AND column_name='address') THEN
        ALTER TABLE public.profiles ADD COLUMN address TEXT;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name='orders' AND column_name='items') THEN
        ALTER TABLE public.orders ADD COLUMN items JSONB DEFAULT '[]'::jsonb;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name='orders' AND column_name='delivery_date') THEN
        ALTER TABLE public.orders ADD COLUMN delivery_date TIMESTAMPTZ;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name='profiles' AND column_name='fcm_token') THEN
        ALTER TABLE public.profiles ADD COLUMN fcm_token TEXT;
    END IF;
END $$;

-- 4. Enable RLS
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

-- 5. Profiles Policies
DROP POLICY IF EXISTS "Public profiles are viewable by everyone." ON public.profiles;
CREATE POLICY "Public profiles are viewable by everyone." ON public.profiles FOR SELECT USING (true);

DROP POLICY IF EXISTS "Users can insert their own profile." ON public.profiles;
CREATE POLICY "Users can insert their own profile." ON public.profiles FOR INSERT WITH CHECK (auth.uid() = id);

DROP POLICY IF EXISTS "Users can update own profile." ON public.profiles;
CREATE POLICY "Users can update own profile." ON public.profiles FOR UPDATE USING (auth.uid() = id);

-- 6. Orders Policies
DROP POLICY IF EXISTS "Customers can view their own orders." ON public.orders;
CREATE POLICY "Customers can view their own orders." ON public.orders FOR SELECT USING (auth.uid() = customer_id);

DROP POLICY IF EXISTS "Drivers can view assigned orders." ON public.orders;
CREATE POLICY "Drivers can view assigned orders." ON public.orders
    FOR SELECT USING (
        auth.uid() = driver_id OR 
        auth.uid() = delivered_by OR 
        (driver_id IS NULL AND EXISTS (
            SELECT 1 FROM public.profiles 
            WHERE id = auth.uid() AND role = 'driver'
        ))
    );

DROP POLICY IF EXISTS "Admins can view all orders." ON public.orders;
CREATE POLICY "Admins can view all orders." ON public.orders FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
);

DROP POLICY IF EXISTS "Users can insert orders." ON public.orders;
CREATE POLICY "Users can insert orders." ON public.orders FOR INSERT WITH CHECK (
    auth.uid() = customer_id OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('driver', 'admin'))
);

DROP POLICY IF EXISTS "Drivers/Admins can update orders." ON public.orders;
CREATE POLICY "Drivers/Admins can update orders." ON public.orders
    FOR UPDATE USING (
        auth.uid() = driver_id OR 
        (driver_id IS NULL AND EXISTS (
            SELECT 1 FROM public.profiles 
            WHERE id = auth.uid() AND role = 'driver'
        )) OR
        EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
    );

-- 8. Cash Registers and Transactions
CREATE TABLE IF NOT EXISTS public.cash_registers (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    driver_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE NOT NULL,
    date DATE DEFAULT CURRENT_DATE NOT NULL,
    opening_balance NUMERIC DEFAULT 0 NOT NULL,
    actual_closing_balance NUMERIC,
    is_closed BOOLEAN DEFAULT false,
    discrepancy_reason TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    reopened_at TIMESTAMPTZ,
    reopened_by UUID REFERENCES public.profiles(id),
    UNIQUE(driver_id, date)
);

CREATE TABLE IF NOT EXISTS public.cash_transactions (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    register_id UUID REFERENCES public.cash_registers(id) ON DELETE CASCADE NOT NULL,
    title TEXT NOT NULL,
    amount NUMERIC NOT NULL,
    is_inflow BOOLEAN NOT NULL,
    type TEXT CHECK (type IN ('sale', 'delivery', 'expense', 'food')),
    timestamp TIMESTAMPTZ DEFAULT NOW()
);

-- RLS for Cash Registers
ALTER TABLE public.cash_registers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Drivers can manage own registers." ON public.cash_registers;
CREATE POLICY "Drivers can manage own registers." ON public.cash_registers
    FOR ALL USING (auth.uid() = driver_id);

DROP POLICY IF EXISTS "Admins can view and update all registers." ON public.cash_registers;
CREATE POLICY "Admins can view and update all registers." ON public.cash_registers
    FOR ALL USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'));

-- RLS for Cash Transactions
DROP POLICY IF EXISTS "Drivers can manage transactions for own registers." ON public.cash_transactions;
CREATE POLICY "Drivers can manage transactions for own registers." ON public.cash_transactions
    FOR ALL USING (
        EXISTS (
            SELECT 1 FROM public.cash_registers 
            WHERE id = register_id AND driver_id = auth.uid()
        )
    );

DROP POLICY IF EXISTS "Admins can manage all transactions." ON public.cash_transactions;
CREATE POLICY "Admins can manage all transactions." ON public.cash_transactions
    FOR ALL USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'));
