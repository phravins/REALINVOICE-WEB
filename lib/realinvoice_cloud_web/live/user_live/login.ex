defmodule RealinvoiceCloudWeb.UserLive.Login do
  @moduledoc """
  Staff login.

  Password is the only path on this page — accounts are provisioned by the
  owner with a password already set (see `priv/repo/seeds.exs`), so there is no
  sign-up link here. "Forgot password?" leads to `UserLive.ForgotPassword`,
  whose emailed login link signs you in so you can set a new password from
  Settings.
  """
  use RealinvoiceCloudWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash}>
      <h1 class="text-xl leading-snug font-semibold tracking-tight">
        <%= if @current_scope do %>
          Confirm it's you. <span class="block text-muted-foreground">Re-enter your password.</span>
        <% else %>
          Your billing back office.
          <span class="block text-muted-foreground">Log in to RealInvoice.</span>
        <% end %>
      </h1>

      <div
        :if={@too_many_attempts}
        id="too-many-attempts"
        role="alert"
        class="mt-6 rounded-md border border-destructive/40 bg-destructive/5 px-3 py-2.5"
      >
        <p class="flex items-center gap-1.5 text-sm font-medium text-destructive">
          <span class="hero-exclamation-triangle-mini size-4 bg-destructive" /> Too many attempts
        </p>
        <p class="mt-1 text-xs text-muted-foreground">{@too_many_attempts}</p>
      </div>

      <.form
        for={@form}
        id="login_form_password"
        action={~p"/users/log-in"}
        phx-submit="submit_password"
        phx-trigger-action={@trigger_submit}
        class="mt-7 space-y-4"
      >
        <div class="space-y-1.5">
          <.label for="login-email" class="text-xs font-medium">Email</.label>
          <.input
            id="login-email"
            readonly={!!@current_scope}
            field={@form[:email]}
            type="email"
            autocomplete="username"
            spellcheck="false"
            placeholder="name@company.in"
            required
            phx-mounted={!@current_scope && JS.focus()}
          />
        </div>

        <div class="space-y-1.5">
          <.label for="login-password" class="text-xs font-medium">Password</.label>
          <div class="relative">
            <.input
              id="login-password"
              field={@form[:password]}
              type="password"
              autocomplete="current-password"
              spellcheck="false"
              placeholder="Enter password"
              class="pr-10"
              required
              phx-mounted={@current_scope && JS.focus()}
            />
            <button
              type="button"
              id="toggle-password"
              aria-label="Show or hide password"
              title="Show or hide password"
              class="absolute inset-y-0 right-0 flex w-10 items-center justify-center rounded-r-md text-muted-foreground transition-colors hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
              phx-click={
                JS.toggle_attribute({"type", "text", "password"}, to: "#login-password")
                |> JS.toggle_class("hidden", to: "#toggle-password .pw-icon")
              }
            >
              <.icon name="hero-eye" class="pw-icon size-4" />
              <.icon name="hero-eye-slash" class="pw-icon hidden size-4" />
            </button>
          </div>
        </div>

        <div class="flex items-center justify-between gap-3 text-xs">
          <label
            for="login-remember"
            class="flex cursor-pointer items-center gap-2 text-muted-foreground"
          >
            <input
              id="login-remember"
              type="checkbox"
              name={@form[:remember_me].name}
              value="true"
              class="size-3.5 rounded border-input accent-foreground"
            /> Keep me logged in
          </label>
          <.link
            :if={!@current_scope}
            id="forgot-password-link"
            navigate={~p"/users/forgot-password"}
            class="font-medium text-primary hover:underline"
          >
            Forgot password?
          </.link>
        </div>

        <button
          type="submit"
          id="login-submit"
          phx-disable-with="Signing in…"
          class="flex h-10 w-full items-center justify-center rounded-md bg-foreground text-sm font-medium text-background shadow-sm transition-colors hover:bg-foreground/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:opacity-60"
        >
          Continue
        </button>
      </.form>

      <p id="login-legal" class="mt-6 text-[11px] leading-5 text-pretty text-muted-foreground">
        By signing in, you understand and agree to our
        <.link
          id="terms-link"
          navigate={~p"/terms"}
          class="whitespace-nowrap font-medium text-foreground underline decoration-1 underline-offset-2 transition-colors hover:text-primary"
        >Terms of Service</.link>
        and <.link
          id="privacy-link"
          navigate={~p"/privacy"}
          class="whitespace-nowrap font-medium text-foreground underline decoration-1 underline-offset-2 transition-colors hover:text-primary"
        >Privacy Policy</.link>.
      </p>
    </Layouts.auth>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    form = to_form(%{"email" => email}, as: "user")

    {:ok,
     socket
     |> assign(form: form, trigger_submit: false, page_title: "Log in")
     # Set by UserSessionController when a limit refused the attempt. Shown
     # inline rather than as a passing toast: it explains why a correct
     # password is being turned away, which the generic error would not.
     |> assign(:too_many_attempts, Phoenix.Flash.get(socket.assigns.flash, :too_many_attempts))}
  end

  @impl true
  def handle_event("submit_password", _params, socket) do
    {:noreply, assign(socket, :trigger_submit, true)}
  end
end
