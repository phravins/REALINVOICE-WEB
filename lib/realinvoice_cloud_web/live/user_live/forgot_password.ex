defmodule RealinvoiceCloudWeb.UserLive.ForgotPassword do
  @moduledoc """
  "Forgot password?" from the login page.

  Emails a one-time login link (the same magic link phx.gen.auth provides).
  It signs the person in, and they set a new password from Settings. The reply
  is identical whether or not the address has an account, so the page cannot
  be used to find out who works here.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Accounts

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash}>
      <h1 class="text-xl leading-snug font-semibold tracking-tight">
        Forgot your password?
        <span class="block text-muted-foreground">We'll email you a sign-in link.</span>
      </h1>

      <p class="mt-3 text-sm text-muted-foreground">
        The link works once. After signing in, set a new password from Settings.
      </p>

      <.form
        for={@form}
        id="login_form_magic"
        action={~p"/users/log-in"}
        phx-submit="submit_magic"
        class="mt-7 space-y-4"
      >
        <div class="space-y-1.5">
          <.label for="login_form_magic_email" class="text-xs font-medium">Email</.label>
          <.input
            field={@form[:email]}
            type="email"
            autocomplete="username"
            spellcheck="false"
            placeholder="name@company.in"
            required
            phx-mounted={JS.focus()}
          />
        </div>

        <button
          type="submit"
          id="send-login-link"
          phx-disable-with="Sending…"
          class="flex h-10 w-full items-center justify-center rounded-md bg-foreground text-sm font-medium text-background shadow-sm transition-colors hover:bg-foreground/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:opacity-60"
        >
          Email me a link
        </button>
      </.form>

      <.link
        navigate={~p"/users/log-in"}
        class="mt-4 flex h-10 w-full items-center justify-center gap-1.5 rounded-md border border-input bg-background text-sm font-medium transition-colors hover:bg-accent hover:text-accent-foreground"
      >
        <.icon name="hero-arrow-left" class="size-4" /> Back to log in
      </.link>

      <p :if={local_mail_adapter?()} class="mt-8 text-xs text-muted-foreground">
        Development mail adapter in use — sent mail shows up at <.link
          href="/dev/mailbox"
          class="underline underline-offset-2"
        >/dev/mailbox</.link>.
      </p>
    </Layouts.auth>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email = get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    {:ok,
     socket
     |> assign(:page_title, "Forgot password")
     |> assign(:form, to_form(%{"email" => email}, as: "user"))}
  end

  @impl true
  def handle_event("submit_magic", %{"user" => %{"email" => email}}, socket) do
    if user = Accounts.get_user_by_email(email) do
      Accounts.deliver_login_instructions(user, &url(~p"/users/log-in/#{&1}"))
    end

    info =
      "If your email is in our system, you will receive instructions for logging in shortly."

    {:noreply,
     socket
     |> put_flash(:info, info)
     |> push_navigate(to: ~p"/users/log-in")}
  end

  defp local_mail_adapter? do
    Application.get_env(:realinvoice_cloud, RealinvoiceCloud.Mailer)[:adapter] ==
      Swoosh.Adapters.Local
  end
end
