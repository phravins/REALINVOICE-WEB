defmodule RealinvoiceCloudWeb.Authorization do
  @moduledoc """
  Permission checks and refusal messages for templates and LiveViews.
  Imported into every view by `RealinvoiceCloudWeb.html_helpers/0`.
  """

  alias RealinvoiceCloud.Accounts.Permissions

  @doc "Whether the current scope may perform `action` — for showing or hiding controls."
  def can?(scope, action), do: Permissions.can?(scope, action)

  @doc "The sentence shown when a context refuses an action."
  def refusal(:forbidden), do: "Your role does not allow that."
  def refusal(:period_locked), do: "That date is in a locked period. Ask the owner to unlock it."
  def refusal(:cancelled), do: "This invoice has been cancelled and cannot be changed."

  def refusal(:has_receipts),
    do: "Receipts have been recorded against this invoice. Cancel those receipts first."

  def refusal(:credited), do: "This invoice has credit notes against it and cannot be cancelled."
  def refusal(:reason_required), do: "Give a reason for the cancellation."
  def refusal(:not_found), do: "That record no longer exists."
  def refusal(:self), do: "You cannot change your own account this way."
  def refusal(:over_allocated), do: "The allocation is more than what is outstanding."
  def refusal(:profile_not_saved), do: "Save the company profile first."
  def refusal(:has_payments), do: "Payments are allocated to this; cancel those first."
  def refusal(:invalid_date), do: "Enter a valid date."
  def refusal(:over_allocated_receipt), do: "The allocation is more than what is outstanding."
  def refusal(_other), do: "That could not be done."
end
