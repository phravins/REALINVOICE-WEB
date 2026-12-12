defmodule RealinvoiceCloud.Repo.Migrations.JournalTheCompanyProfile do
  @moduledoc """
  Puts an already-saved company profile in the sync journal, so desks receive it.

  From now on every save journals the profile (`Company.update_profile/2`), and a
  desk prints what it pulls as the supplier on its own invoices. A profile saved
  before this change has no journal entry, so without this one a desk would keep
  printing no seller details until somebody happened to save the profile again.

  One entry, and only when a profile row exists: a business that has never saved
  its profile has nothing to send yet. A desk pulling from scratch reads the whole
  journal, so this reaches desks registered later as well.
  """
  use Ecto.Migration

  # Journal.company_table/0 and Journal.company_uid/0, written out: a migration must
  # not depend on application code that may change after it has run.
  @table "company_profile"
  @uid "00000000-0000-4000-8000-00000000c0de"

  def up do
    execute("""
    INSERT INTO sync_changes (table_name, uid, op, inserted_at)
    SELECT '#{@table}', '#{@uid}'::uuid, 'upsert', now()
    WHERE EXISTS (SELECT 1 FROM company_profiles)
    """)
  end

  def down do
    execute("DELETE FROM sync_changes WHERE table_name = '#{@table}'")
  end
end
