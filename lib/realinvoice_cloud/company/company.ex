defmodule RealinvoiceCloud.Company do
  @moduledoc """
  The business's own setup: its profile, its financial years, how its
  documents are numbered, and which periods are locked.

  ## Period locking

  A date is locked when it falls on or before `books_locked_until`, or inside a
  financial year that has been closed. Office documents dated in a locked
  period cannot be created, changed or cancelled (`ensure_open/1`), so figures
  already handed to the accountant or filed cannot shift underneath them.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Company.NumberSeries
  alias RealinvoiceCloud.Company.Profile
  alias RealinvoiceCloud.Connectivity.Journal
  alias RealinvoiceCloud.Gst.States
  alias RealinvoiceCloud.Repo

  ## Profile

  @doc """
  The saved profile, or an unsaved one prefilled from the startup environment
  (`INVOICE_BUSINESS_*`) until the owner saves it.
  """
  def profile do
    Repo.one(from p in Profile, order_by: [asc: p.id], limit: 1) || default_profile()
  end

  defp default_profile do
    env = Application.get_env(:realinvoice_cloud, :invoice_issuer, [])

    %Profile{
      legal_name: env[:name] || "RealInvoice",
      address: env[:address],
      gstin: env[:gstin],
      state: env[:state] || States.from_gstin(env[:gstin]) || configured_home_state(),
      email: env[:email],
      phone: env[:phone]
    }
  end

  def change_profile(%Profile{} = profile, attrs \\ %{}), do: Profile.changeset(profile, attrs)

  @doc "Saves the profile. Owner only."
  def update_profile(%Scope{} = scope, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_company) do
      profile = profile()
      changeset = Profile.changeset(profile, attrs)

      Repo.transact(fn ->
        with {:ok, saved} <- Repo.insert_or_update(changeset) do
          Audit.record!(scope, "company.update", saved,
            summary: "Updated the company profile",
            changes: Audit.diff(changeset)
          )

          # Every billing desk prints these details on its own invoices, so a
          # change is journalled for them to pull, in the same transaction.
          Journal.record!(Journal.company_table(), Journal.company_uid())

          {:ok, saved}
        end
      end)
    end
  end

  @doc """
  The supplier details as the invoice document prints them.
  """
  def issuer do
    p = profile()

    %{
      name: p.trade_name || p.legal_name,
      legal_name: p.legal_name,
      address: p.address,
      gstin: p.gstin,
      pan: p.pan,
      state: p.state,
      email: p.email,
      phone: p.phone,
      bank_name: p.bank_name,
      bank_account: p.bank_account,
      ifsc: p.ifsc,
      upi_id: p.upi_id,
      terms: p.invoice_terms
    }
  end

  @doc "The state the business is registered in, for the intra/inter-state test."
  def home_state, do: profile().state || configured_home_state()

  defp configured_home_state,
    do: Application.get_env(:realinvoice_cloud, :home_state, "Tamil Nadu")

  ## Financial years

  @doc """
  Every financial year on record, newest first. The current year is created
  on first use, so there is always at least one.
  """
  def list_financial_years(today \\ Date.utc_today()) do
    ensure_financial_year(today)
    Repo.all(from f in FinancialYear, order_by: [desc: f.starts_on])
  end

  @doc "The record for the year `date` falls in, creating it if needed."
  def ensure_financial_year(%Date{} = date) do
    start = FinancialYear.start_of(date)

    case Repo.get_by(FinancialYear, starts_on: start) do
      nil ->
        Repo.insert!(FinancialYear.build(date),
          on_conflict: :nothing,
          conflict_target: :starts_on
        )

        Repo.get_by!(FinancialYear, starts_on: start)

      year ->
        year
    end
  end

  @doc "Closes a financial year, locking every date in it. Owner only."
  def close_financial_year(%Scope{} = scope, %FinancialYear{} = year) do
    set_year_status(scope, year, "closed")
  end

  @doc "Reopens a closed financial year. Owner only, and audited."
  def reopen_financial_year(%Scope{} = scope, %FinancialYear{} = year) do
    set_year_status(scope, year, "open")
  end

  defp set_year_status(scope, year, status) do
    with :ok <- Permissions.authorize(scope, :lock_period) do
      changes =
        if status == "closed",
          do: [
            status: "closed",
            closed_at: DateTime.utc_now(:second),
            closed_by: scope.user.email
          ],
          else: [status: "open", closed_at: nil, closed_by: nil]

      Repo.transact(fn ->
        with {:ok, saved} <- year |> Ecto.Changeset.change(changes) |> Repo.update() do
          Audit.record!(
            scope,
            "financial_year.#{if status == "closed", do: "close", else: "reopen"}",
            saved,
            summary: "#{String.capitalize(status)} FY #{saved.label}"
          )

          {:ok, saved}
        end
      end)
    end
  end

  ## Period lock

  @doc "The \"books locked up to\" date, or `nil`."
  def books_locked_until, do: profile().books_locked_until

  @doc """
  Sets (or clears, with `nil`) the date up to which the books are locked.
  Owner only. The profile must have been saved first.
  """
  def lock_books_until(%Scope{} = scope, date) do
    with :ok <- Permissions.authorize(scope, :lock_period),
         %Profile{id: id} = profile when not is_nil(id) <- profile() do
      Repo.transact(fn ->
        with {:ok, saved} <-
               profile |> Ecto.Changeset.change(books_locked_until: date) |> Repo.update() do
          Audit.record!(scope, "period.lock", saved,
            summary:
              if(date,
                do: "Locked the books up to #{Date.to_iso8601(date)}",
                else: "Unlocked the books"
              ),
            changes: %{books_locked_until: [profile.books_locked_until, date]}
          )

          {:ok, saved}
        end
      end)
    else
      %Profile{} -> {:error, :profile_not_saved}
      error -> error
    end
  end

  @doc "Whether `date` is in a locked period."
  def locked?(nil), do: false

  def locked?(%Date{} = date) do
    lock = books_locked_until()

    (lock != nil and Date.compare(date, lock) != :gt) or
      Repo.exists?(
        from f in FinancialYear,
          where: f.status == "closed" and f.starts_on <= ^date and f.ends_on >= ^date
      )
  end

  @doc "`:ok`, or `{:error, :period_locked}` when any of the dates is locked."
  def ensure_open(dates) do
    if dates |> List.wrap() |> Enum.any?(&locked?/1),
      do: {:error, :period_locked},
      else: :ok
  end

  ## Numbering

  @doc "Every series, saved or default, in a fixed order."
  def list_number_series do
    saved = Repo.all(NumberSeries) |> Map.new(&{&1.doc_type, &1})
    Enum.map(NumberSeries.doc_types(), &Map.get(saved, &1, NumberSeries.default(&1)))
  end

  @doc "The series for a document type."
  def number_series(doc_type) do
    Repo.get_by(NumberSeries, doc_type: doc_type) || NumberSeries.default(doc_type)
  end

  def change_number_series(%NumberSeries{} = series, attrs \\ %{}),
    do: NumberSeries.changeset(series, attrs)

  @doc "Saves a series. Owner only; existing numbers are never renumbered."
  def update_number_series(%Scope{} = scope, %NumberSeries{} = series, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_company) do
      changeset = NumberSeries.changeset(series, attrs)

      Repo.transact(fn ->
        with {:ok, saved} <- Repo.insert_or_update(changeset) do
          Audit.record!(scope, "numbering.update", saved,
            summary: "Changed #{NumberSeries.label(saved.doc_type)} numbering",
            changes: Audit.diff(changeset)
          )

          {:ok, saved}
        end
      end)
    end
  end

  @doc """
  The next number in a series for `date`, counting on from the highest number
  already used in `queryable`'s `field` with the same prefix. Numbers in any
  other shape are ignored, so an old or synced series cannot derail the count.

  Call it inside the transaction that inserts the document and let the unique
  index decide a race (callers retry on a clash).
  """
  def next_number(doc_type, %Date{} = date, queryable, field) when is_atom(field) do
    series = number_series(doc_type)
    base = NumberSeries.base(series, date)
    pattern = "^" <> Regex.escape(base) <> "[0-9]+$"
    start = String.length(base) + 1

    last =
      queryable
      |> where([d], fragment("? ~ ?", field(d, ^field), ^pattern))
      |> select(
        [d],
        max(fragment("CAST(substring(? from ?::integer) AS integer)", field(d, ^field), ^start))
      )
      |> Repo.one()

    NumberSeries.format(series, date, (last || 0) + 1)
  end
end
