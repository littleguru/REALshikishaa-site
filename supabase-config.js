// ========================================
// SHIKISHAA SUPABASE CONFIGURATION
// ========================================

const SUPABASE_URL = "https://eygqsukulturxmbjhaxq.supabase.co";

const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_B6kaVm52eA4F7p8Nsu-tmw_K9cXrZVP";

// Initialize Supabase
const { createClient } = window.supabase;

window.shikishaaSupabase = createClient(
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY,
    {
        db: {
            schema: "shikishaa"
        }
    }
);

console.log("Shikishaa Supabase client initialized");
