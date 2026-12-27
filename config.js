// Health Hub settings. These Supabase values are meant to be public: the database's
// row-level security rules are what keep each person's data private.
// Never put the "service_role" / secret key here.
window.HH_CONFIG = {
  supabaseUrl: 'https://tldbofbnqdloddgivktk.supabase.co',
  supabaseKey: 'sb_publishable_ojGgf3pyV1xCYTnNcIOJLA_KVrZZjdS',
  // Accounts with their own design, by account id (not the email: this file is public)
  looks: { '260b278f-1b26-4873-8721-d7eaf96d3ff2': 'iron' }
};
