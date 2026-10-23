defmodule RealinvoiceCloud.Accounts.Permissions do
  @moduledoc """
  What each role may do. The single source of truth for authorisation.

  | Role | Can |
  |---|---|
  | owner | everything |
  | accountant | see every register and report, export, read the audit log — never change a document |
  | billing | customers, items, sales invoices, customer receipts |
  | purchase | vendors, categories, purchase bills and attachments, vendor payments |

  Checked in three places, so no single forgotten check opens a door: the
  LiveView `on_mount` (`RealinvoiceCloudWeb.UserAuth`), each event that writes,
  and the context function that does the write.
  """

  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Accounts.User

  @actions ~w(
    view_dashboard
    view_sales manage_sales cancel_invoice manage_receipts
    view_catalogue manage_catalogue
    view_purchases manage_purchases
    view_reports export
    manage_company manage_users manage_nodes lock_period view_audit backup delete_records
  )a

  @grants %{
    "owner" => @actions,
    "accountant" =>
      ~w(view_dashboard view_sales view_catalogue view_purchases view_reports export view_audit)a,
    "billing" =>
      ~w(view_dashboard view_sales manage_sales manage_receipts view_catalogue manage_catalogue)a,
    "purchase" => ~w(view_dashboard view_purchases manage_purchases view_catalogue)a
  }

  @labels %{
    "owner" => "Owner",
    "accountant" => "Accountant",
    "billing" => "Billing staff",
    "purchase" => "Purchase staff"
  }

  @descriptions %{
    "owner" => "Full access, including settings, users, billing desks, period lock and backup.",
    "accountant" => "Sees every register and report and can export; cannot change documents.",
    "billing" => "Customers, items, sales invoices and customer receipts.",
    "purchase" => "Vendors, purchase bills with attachments, and vendor payments."
  }

  @doc "Every action the app checks."
  def actions, do: @actions

  @doc """
  Whether a user (or a scope's user) may perform `action`. An inactive user
  may do nothing.
  """
  def can?(%Scope{user: user}, action), do: can?(user, action)

  def can?(%User{active: true, role: role}, action) when action in @actions,
    do: action in Map.get(@grants, role, [])

  def can?(_user, _action), do: false

  @doc "Returns `:ok` or `{:error, :forbidden}`."
  def authorize(subject, action) do
    if can?(subject, action), do: :ok, else: {:error, :forbidden}
  end

  @doc "A role's display name."
  def label(role), do: Map.get(@labels, role, role)

  @doc "A role's one-line description."
  def description(role), do: Map.get(@descriptions, role, "")
end
