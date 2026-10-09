defmodule RealinvoiceCloudWeb.LegalLive do
  @moduledoc """
  The Terms of Service (`/terms`) and Privacy Policy (`/privacy`) linked from
  the login page. Readable signed in or out.

  The business named here is the one in the company profile
  (`Company.profile/0`), so the pages name whoever runs this RealInvoice
  account and their contact address rather than a placeholder.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Company

  @updated ~D[2026-10-09]

  @impl true
  def mount(_params, _session, socket) do
    profile = Company.profile()

    {:ok,
     socket
     |> assign(:business, profile.trade_name || profile.legal_name || "the business")
     |> assign(:contact, profile.email)
     |> assign(:updated, @updated)}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    title =
      if socket.assigns.live_action == :terms, do: "Terms of Service", else: "Privacy Policy"

    {:noreply, assign(socket, :page_title, title)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} wide>
      <article id={"legal-#{@live_action}"} class="text-sm leading-relaxed text-muted-foreground">
        <nav class="mb-6 flex items-center gap-1 text-xs" aria-label="Legal pages">
          <.link
            navigate={~p"/terms"}
            aria-current={@live_action == :terms && "page"}
            class={[
              "rounded-md px-2.5 py-1 transition-colors hover:bg-accent hover:text-foreground",
              @live_action == :terms && "bg-accent font-medium text-foreground"
            ]}
          >
            Terms of Service
          </.link>
          <.link
            navigate={~p"/privacy"}
            aria-current={@live_action == :privacy && "page"}
            class={[
              "rounded-md px-2.5 py-1 transition-colors hover:bg-accent hover:text-foreground",
              @live_action == :privacy && "bg-accent font-medium text-foreground"
            ]}
          >
            Privacy Policy
          </.link>
        </nav>

        <h1 class="text-2xl font-semibold tracking-tight text-foreground">{@page_title}</h1>
        <p class="mt-1 text-xs">Last updated {date(@updated)}</p>

        <.terms :if={@live_action == :terms} business={@business} contact={@contact} />
        <.privacy :if={@live_action == :privacy} business={@business} contact={@contact} />

        <div class="mt-12 flex flex-wrap items-center justify-between gap-3 border-t border-border pt-6 text-xs">
          <.link
            navigate={if @current_scope, do: ~p"/", else: ~p"/users/log-in"}
            class="inline-flex items-center gap-1.5 font-medium text-foreground hover:text-primary"
          >
            <.icon name="hero-arrow-left" class="size-3.5" />
            {if @current_scope, do: "Back to RealInvoice", else: "Back to log in"}
          </.link>
          <.link
            :if={@live_action == :terms}
            navigate={~p"/privacy"}
            class="underline underline-offset-2 hover:text-foreground"
          >
            Read the Privacy Policy
          </.link>
          <.link
            :if={@live_action == :privacy}
            navigate={~p"/terms"}
            class="underline underline-offset-2 hover:text-foreground"
          >
            Read the Terms of Service
          </.link>
        </div>
      </article>
    </Layouts.auth>
    """
  end

  attr :business, :string, required: true
  attr :contact, :string, default: nil

  defp terms(assigns) do
    ~H"""
    <.legal_section title="1. About these terms">
      <p>
        These terms apply to everyone who signs in to the RealInvoice back office run by
        <strong class="font-medium text-foreground">{@business}</strong>
        ("the business", "we"). By signing in you agree to them. If you do not agree, do not sign in.
      </p>
    </.legal_section>

    <.legal_section title="2. Your account">
      <ul class="list-disc space-y-1.5 pl-5">
        <li>
          Accounts are created only by the business owner. There is no public sign-up, and an
          account is for one named person.
        </li>
        <li>
          Keep your password private and do not share your account. Tell the owner straight away if
          you think someone else has used it.
        </li>
        <li>
          Your role (owner, accountant, billing or purchase) decides what you can see and change. Do
          not try to reach records or actions your role does not allow.
        </li>
        <li>The owner can change your role or deactivate your account at any time.</li>
      </ul>
    </.legal_section>

    <.legal_section title="3. Acceptable use">
      <p>Use RealInvoice only for the business's own records. You must not:</p>
      <ul class="mt-2 list-disc space-y-1.5 pl-5">
        <li>
          enter information you know to be false, or raise invoices for supplies that did not happen;
        </li>
        <li>upload files that contain malware or that you have no right to share;</li>
        <li>
          interfere with the service, its billing-desk sync, or its security controls, or try to
          get around sign-in limits;
        </li>
        <li>copy, resell or reverse engineer the service.</li>
      </ul>
    </.legal_section>

    <.legal_section title="4. Records, GST and accounts">
      <p>
        RealInvoice is an operational register for invoices, bills, receipts, payments and GST
        visibility. It is not a full accounting system and does not give tax or legal advice. The
        business is responsible for the accuracy of its records and of any return it files. Check
        figures with your accountant before filing.
      </p>
      <p class="mt-2">
        Tax invoices are never deleted. They are cancelled with a reason, and the number stays
        used. Actions that change records are kept in an audit log, and periods the owner locks
        cannot be edited.
      </p>
    </.legal_section>

    <.legal_section title="5. The business's data">
      <p>
        Records entered here belong to the business. How personal information in them is handled
        is described in the <.link
          navigate={~p"/privacy"}
          class="font-medium text-foreground underline underline-offset-2"
        >
          Privacy Policy
        </.link>.
      </p>
    </.legal_section>

    <.legal_section title="6. Availability and changes">
      <p>
        We work to keep the service available and secure, but it may sometimes be unavailable for
        maintenance or for reasons outside our control. Features may change over time.
      </p>
    </.legal_section>

    <.legal_section title="7. Liability">
      <p>
        The service is provided "as is". To the extent the law allows, we are not liable for indirect
        or consequential loss, or for loss caused by inaccurate information entered into the
        service. Nothing in these terms limits liability that cannot be limited under Indian law.
      </p>
    </.legal_section>

    <.legal_section title="8. Governing law">
      <p>
        These terms are governed by the laws of India. Disputes are subject to the courts that have
        jurisdiction where the business has its registered office.
      </p>
    </.legal_section>

    <.legal_section title="9. Changes and contact">
      <p>
        We may update these terms. The date at the top shows the latest version, and continuing to
        sign in after a change means you accept it. Questions:
        <.contact business={@business} contact={@contact} />
      </p>
    </.legal_section>
    """
  end

  attr :business, :string, required: true
  attr :contact, :string, default: nil

  defp privacy(assigns) do
    ~H"""
    <.legal_section title="1. Who we are">
      <p>
        This RealInvoice back office is run by <strong class="font-medium text-foreground">{@business}</strong>, which decides how the
        personal data in it is used (the Data Fiduciary under the Digital Personal Data Protection
        Act, 2023). This policy covers the people who sign in, and the customers and vendors
        whose details appear in the business's records.
      </p>
    </.legal_section>

    <.legal_section title="2. What we collect">
      <ul class="list-disc space-y-1.5 pl-5">
        <li>
          <span class="font-medium text-foreground">Your account:</span>
          name, email, phone, job title, profile photo and role.
        </li>
        <li>
          <span class="font-medium text-foreground">Security records:</span>
          sign-in times, the IP address of sign-in attempts (to stop password guessing), session
          tokens, and an audit log of the changes you make.
        </li>
        <li>
          <span class="font-medium text-foreground">Business records:</span>
          customer and vendor names, GSTINs, PANs, addresses and contact details, invoices, bills,
          receipts, payments, and any files attached to them.
        </li>
        <li>
          <span class="font-medium text-foreground">Billing-desk sync:</span>
          the records each registered billing desk sends, and when it last connected.
        </li>
      </ul>
    </.legal_section>

    <.legal_section title="3. Why we use it">
      <ul class="list-disc space-y-1.5 pl-5">
        <li>to run the business's sales and purchase register and track what is owed;</li>
        <li>to prepare GST figures and exports for the business and its accountant;</li>
        <li>to keep accounts secure and to show who changed what;</li>
        <li>to meet legal duties, including keeping records that GST law requires.</li>
      </ul>
      <p class="mt-2">We do not sell personal data, and we do not use it for advertising.</p>
    </.legal_section>

    <.legal_section title="4. Cookies and browser storage">
      <p>
        We use a session cookie to keep you signed in and, if you tick "Keep me logged in", a cookie
        that lasts 14 days. Your browser also remembers your theme and whether the sidebar is
        collapsed. There are no advertising or tracking cookies.
      </p>
    </.legal_section>

    <.legal_section title="5. Who can see it">
      <p>
        People with an account see only what their role allows. Data may also be shared with
        service providers that host the service or send its email, with people the business sends
        exports to (such as its accountant), and with authorities when the law requires it.
      </p>
    </.legal_section>

    <.legal_section title="6. How we protect it">
      <p>
        Passwords are stored only as one-way hashes. Billing-desk tokens are stored as hashes, and
        their signing secrets are encrypted. Desk sync works only over HTTPS. Access is limited by
        role, sign-in attempts are rate limited, attached files are kept in private storage, and
        backups never include passwords or secret keys.
      </p>
    </.legal_section>

    <.legal_section title="7. How long we keep it">
      <p>
        Business records are kept for as long as GST law requires. Under the CGST Act this is
        generally at least 72 months from the due date of the annual return for the year they relate
        to. Accounts that are no longer needed are deactivated, and their personal details are removed
        when they no longer need to be kept.
      </p>
    </.legal_section>

    <.legal_section title="8. Your rights">
      <p>
        You can ask to see, correct or update your personal data, and ask for it to be erased where
        the law does not require us to keep it. You can also raise a grievance with us. If we do
        not resolve it, you may complain to the Data Protection Board of India.
      </p>
    </.legal_section>

    <.legal_section title="9. Children">
      <p>RealInvoice is a tool for businesses and is not meant for anyone under 18.</p>
    </.legal_section>

    <.legal_section title="10. Changes and contact">
      <p>
        We may update this policy. The date at the top shows the latest version. To use your rights
        or ask a question: <.contact business={@business} contact={@contact} />
      </p>
    </.legal_section>
    """
  end

  attr :title, :string, required: true
  slot :inner_block, required: true

  defp legal_section(assigns) do
    ~H"""
    <section class="mt-8">
      <h2 class="mb-2 text-base font-semibold text-foreground">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :business, :string, required: true
  attr :contact, :string, default: nil

  defp contact(assigns) do
    ~H"""
    <span :if={@contact}>
      write to {@business} at <a
        href={"mailto:#{@contact}"}
        class="font-medium text-foreground underline underline-offset-2"
      >
        {@contact}
      </a>.
    </span>
    <span :if={!@contact}>contact {@business}, the business owner.</span>
    """
  end
end
