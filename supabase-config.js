// Shared project root. Never append /rest/v1 here.
const SUPABASE_URL = "https://eygqsukulturxmbjhaxq.supabase.co";
const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_B6kaVm52eA4F7p8Nsu-tmw_K9cXrZVP";

if (window.supabase) {
  window.shikishaaSupabase = window.supabase.createClient(
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY
  );
}
