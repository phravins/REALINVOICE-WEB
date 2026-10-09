defmodule RealinvoiceCloudWeb.ProfileLive do
  @moduledoc """
  A person's own profile: a generated banner, their photo, who they are, and
  what they have done in the back office.

  The banner is drawn for each person by `RealinvoiceCloudWeb.Banner` from their
  id and a seed — nothing is stored but the seed, and "Shuffle banner" simply
  bumps it. The photo is uploaded straight from the page; until there is one,
  their initials sit on their banner's colour.

  Every money figure is net of credit notes raised against the invoices it
  counts, like every other revenue figure in the back office.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloudWeb.Banner
  alias RealinvoiceCloudWeb.Uploads

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:user, user)
     |> assign(:page_title, Accounts.display_name(user))
     |> load_work()
     |> allow_upload(:avatar,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
       max_file_size: 2_000_000,
       auto_upload: true,
       progress: &handle_progress/3
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, assign(socket, :form, to_form(Accounts.change_user_profile(socket.assigns.user)))}
  end

  defp load_work(socket) do
    email = socket.assigns.user.email

    socket
    |> assign(:stats, Sales.profile_stats(email))
    |> assign(:activity, Sales.recent_activity(email))
  end

  # Keeps the top bar's avatar and name in step with the page without a reload.
  defp put_user(socket, user) do
    socket
    |> assign(:user, user)
    |> assign(:current_scope, %{socket.assigns.current_scope | user: user})
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    changeset =
      socket.assigns.user
      |> Accounts.change_user_profile(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"user" => params}, socket) do
    case Accounts.update_user_profile(socket.assigns.user, params) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_user(user)
         |> assign(:page_title, Accounts.display_name(user))
         |> put_flash(:info, "Profile updated.")
         |> push_patch(to: ~p"/profile")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("shuffle_banner", _params, socket) do
    {:ok, user} = Accounts.shuffle_banner(socket.assigns.user)
    {:noreply, put_user(socket, user)}
  end

  def handle_event("remove_photo", _params, socket) do
    old = socket.assigns.user.avatar_path
    {:ok, user} = Accounts.update_user_avatar(socket.assigns.user, nil)
    Uploads.delete_avatar(old)

    {:noreply, socket |> put_user(user) |> put_flash(:info, "Photo removed.")}
  end

  # The file input needs a validate binding for LiveView to track the upload.
  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :avatar, ref)}
  end

  # Auto-upload: as soon as the file is fully received it becomes the photo —
  # no separate "save" step for something that is obviously meant to be kept.
  def handle_progress(:avatar, entry, socket) do
    if entry.done? do
      user = socket.assigns.user

      path =
        consume_uploaded_entry(socket, entry, fn %{path: tmp} ->
          {:ok, Uploads.store_avatar(user.id, tmp, entry.client_name)}
        end)

      old = user.avatar_path
      {:ok, user} = Accounts.update_user_avatar(user, path)
      Uploads.delete_avatar(old)

      {:noreply, socket |> put_user(user) |> put_flash(:info, "Photo updated.")}
    else
      {:noreply, socket}
    end
  end

  defp upload_error_text(:too_large), do: "That photo is over 2 MB."
  defp upload_error_text(:not_accepted), do: "Use a JPG, PNG or WebP image."
  defp upload_error_text(:too_many_files), do: "Choose one photo."
  defp upload_error_text(_other), do: "That photo could not be uploaded."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active={:profile} title="Profile">
      <%!-- The banner runs edge to edge of the content area, under the top bar. --%>
      <div class="-mx-4 -mt-8 sm:-mx-8">
        <div
          id="profile-banner"
          class="relative h-40 overflow-hidden bg-muted sm:h-56 dark:brightness-90"
        >
          {Phoenix.HTML.raw(Banner.svg(@user))}
        </div>
      </div>
      
      <form
        id="avatar-upload-form"
        phx-change="validate_upload"
        phx-submit="validate_upload"
        class="hidden"
      >
        <.live_file_input upload={@uploads.avatar} />
      </form>
      
      <%!-- Only the photo rises into the banner; the name and actions sit below
      it, on the page background, where they are always legible. --%>
      <header class="relative mx-auto flex max-w-6xl flex-col gap-4 sm:flex-row sm:items-start sm:gap-6">
        <div class="group relative -mt-14 w-fit sm:-mt-20">
          <.user_avatar
            user={@user}
            size="xl"
            id="profile-avatar"
            class="shadow-md ring-4 ring-background"
          />
          <label
            for={@uploads.avatar.ref}
            class="absolute inset-0 flex cursor-pointer items-center justify-center rounded-full bg-black/0 text-white opacity-0 transition group-hover:bg-black/40 group-hover:opacity-100"
            title="Change photo"
          >
            <.icon name="hero-camera" class="size-7" /> <span class="sr-only">Change photo</span>
          </label>
        </div>
        
        <div class="min-w-0 flex-1 sm:pt-4">
          <h2 id="profile-name" class="truncate text-xl font-semibold">
            {Accounts.display_name(@user)}
          </h2>
          
          <p class="text-sm text-muted-foreground">
            {@user.job_title || "Back-office " <> role_label(@user.role)}
          </p>
          
          <div class="mt-2 flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-tertiary-foreground">
            <span class="inline-flex items-center gap-1.5">
              <.icon name="hero-shield-check" class="size-3.5" /> {String.capitalize(
                role_label(@user.role)
              )}
            </span>
            
            <span class="inline-flex items-center gap-1.5">
              <.icon name="hero-envelope" class="size-3.5" /> {@user.email}
            </span>
            
            <span class="inline-flex items-center gap-1.5">
              <.icon name="hero-calendar" class="size-3.5" />
              Joined {date(DateTime.to_date(@user.inserted_at))}
            </span>
          </div>
        </div>
        
        <div class="flex items-center gap-2 sm:pt-4">
          <.link :if={@live_action != :edit} patch={~p"/profile/edit"}>
            <.button id="edit-profile" variant="outline" size="sm">
              <.icon name="hero-pencil-square" class="mr-1.5 size-4" /> Edit profile
            </.button>
          </.link>
          
          <.dropdown_menu id="profile-menu">
            <.dropdown_menu_trigger
              class="flex size-9 items-center justify-center rounded-full border border-border transition-colors hover:bg-accent"
              aria-label="More profile actions"
            >
              <.icon name="hero-ellipsis-horizontal" class="size-5" />
            </.dropdown_menu_trigger>
            
            <.dropdown_menu_content align="end" class="w-56">
              <Layouts.menu_link patch={~p"/profile/edit"} icon="hero-pencil-square">
                Edit profile
              </Layouts.menu_link>
              
              <Layouts.menu_link
                id="shuffle-banner"
                phx-click="shuffle_banner"
                icon="hero-arrow-path"
              >
                Shuffle banner
              </Layouts.menu_link>
              
              <Layouts.menu_link
                :if={@user.avatar_path}
                id="remove-photo"
                phx-click="remove_photo"
                icon="hero-trash"
              >
                Remove photo
              </Layouts.menu_link>
               <.dropdown_menu_separator />
              <Layouts.menu_link navigate={~p"/settings?tab=account"} icon="hero-key">
                Account &amp; security
              </Layouts.menu_link>
            </.dropdown_menu_content>
          </.dropdown_menu>
        </div>
      </header>
      
      <div
        :for={entry <- @uploads.avatar.entries}
        class="mx-auto mt-4 max-w-6xl text-xs text-muted-foreground"
      >
        Uploading {entry.client_name} — {entry.progress}%
        <p :for={err <- upload_errors(@uploads.avatar, entry)} class="text-destructive">
          {upload_error_text(err)}
        </p>
      </div>
      
      <p
        :for={err <- upload_errors(@uploads.avatar)}
        class="mx-auto mt-4 max-w-6xl text-xs text-destructive"
      >
        {upload_error_text(err)}
      </p>
      
      <div class="mx-auto mt-10 grid max-w-6xl gap-8 lg:grid-cols-[15rem_minmax(0,1fr)_17rem]">
        <%!-- Left: how to reach them --%>
        <aside class="space-y-6">
          <ul class="space-y-3 text-sm">
            <li class="flex items-start gap-3">
              <.icon name="hero-phone" class="mt-0.5 size-4 shrink-0 text-tertiary-foreground" />
              <span :if={@user.phone}>{@user.phone}</span>
              <.link
                :if={!@user.phone}
                patch={~p"/profile/edit"}
                class="text-tertiary-foreground hover:underline"
              >
                Add a phone number
              </.link>
            </li>
            
            <li class="flex items-start gap-3">
              <.icon name="hero-envelope" class="mt-0.5 size-4 shrink-0 text-tertiary-foreground" />
              <a href={"mailto:" <> @user.email} class="break-all hover:underline">{@user.email}</a>
            </li>
          </ul>
          
          <label
            for={@uploads.avatar.ref}
            class="flex h-9 w-full cursor-pointer items-center justify-center gap-2 rounded-full bg-primary px-4 text-sm font-medium text-primary-foreground shadow-sm transition hover:bg-primary/90"
          >
            <.icon name="hero-camera" class="size-4" /> {if @user.avatar_path,
              do: "Change photo",
              else: "Add a photo"}
          </label>
          
          <div class="border-t border-border pt-5">
            <p class="text-2xs font-semibold tracking-wider text-faint-foreground uppercase">
              This month
            </p>
            
            <p class="mt-1 text-xl font-semibold tabular-nums">
              {money(@stats.billed_this_month)}
            </p>
            
            <p class="text-xs text-tertiary-foreground">
              across {@stats.invoices_this_month} {pluralise(
                @stats.invoices_this_month,
                "invoice"
              )} you raised
            </p>
          </div>
        </aside>
         <%!-- Middle: what they have done, or the edit form --%>
        <main class="min-w-0 space-y-8">
          <section :if={@live_action == :edit} id="profile-edit">
            <.section_heading
              title="Edit profile"
              description="Your name and title show on your profile and in the top bar. Email and password live under Account & security."
            />
            <.form
              for={@form}
              id="profile-form"
              phx-change="validate"
              phx-submit="save"
              class="space-y-5"
            >
              <div class="grid gap-5 sm:grid-cols-2">
                <.form_item>
                  <.form_label field={@form[:name]}>Full name</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:name]}
                      type="text"
                      placeholder="Anitha Raman"
                      phx-mounted={JS.focus()}
                    />
                  </.form_control>
                   <.form_message field={@form[:name]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:job_title]}>Job title</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:job_title]}
                      type="text"
                      placeholder="Accounts manager"
                    />
                  </.form_control>
                   <.form_message field={@form[:job_title]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:phone]}>Phone</.form_label>
                  
                  <.form_control>
                    <.input field={@form[:phone]} type="tel" placeholder="+91 98400 11223" />
                  </.form_control>
                   <.form_message field={@form[:phone]} />
                </.form_item>
              </div>
              
              <div class="flex gap-2">
                <.button id="save-profile" phx-disable-with="Saving…">Save profile</.button>
                <.link patch={~p"/profile"}>
                  <.button type="button" variant="ghost">Cancel</.button>
                </.link>
              </div>
            </.form>
          </section>
          
          <section id="profile-stats">
            <.section_heading
              title="Your work"
              description="Invoices you raised in the back office, net of any credit notes against them."
            />
            <div class="grid gap-4 sm:grid-cols-3">
              <.stat label="Invoices raised" value={to_string(@stats.invoice_count)} />
              <.stat label="Billed, all time" value={money(@stats.billed_all_time)} />
              <.stat label="Customers added" value={to_string(@stats.customer_count)} />
            </div>
          </section>
          
          <section id="profile-activity">
            <.section_heading title="Recent activity" />
            <ul :if={@activity != []} class="divide-y divide-border border-y border-border">
              <li :for={entry <- @activity} class="flex items-center gap-3 py-3">
                <.activity_entry entry={entry} />
              </li>
            </ul>
            
            <.empty_state
              :if={@activity == []}
              icon="hero-sparkles"
              title="Nothing yet"
              message="Invoices and customers you create will show up here."
            />
          </section>
        </main>
         <%!-- Right: get something done --%>
        <aside>
          <div
            id="quick-actions"
            class="relative overflow-hidden rounded-xl bg-primary/10 p-5 dark:bg-primary/15"
          >
            <div class="pointer-events-none absolute -top-6 -right-6 size-28 rounded-full bg-primary/10" />
            <div class="pointer-events-none absolute -bottom-10 -left-8 size-32 rounded-full bg-primary/5" />
            <p class="relative text-2xs font-semibold tracking-wider text-primary uppercase">
              Quick actions
            </p>
            
            <div class="relative mt-4 flex items-end gap-2 text-primary">
              <.icon name="hero-document-text" class="size-10" />
              <.icon name="hero-user-plus" class="size-7 opacity-80" />
              <.icon name="hero-cube" class="size-6 opacity-60" />
            </div>
            
            <p class="relative mt-3 text-sm text-foreground">
              Raise an invoice, record a customer or add to the catalogue.
            </p>
            
            <div class="relative mt-4 flex flex-col gap-2">
              <.link navigate={~p"/invoices/new"}>
                <.button size="sm" class="w-full justify-between">
                  New invoice <.icon name="hero-arrow-right" class="size-4" />
                </.button>
              </.link>
              
              <.link navigate={~p"/customers/new"}>
                <.button size="sm" variant="outline" class="w-full justify-between bg-background">
                  New customer <.icon name="hero-arrow-right" class="size-4" />
                </.button>
              </.link>
              
              <.link navigate={~p"/items/new"}>
                <.button size="sm" variant="outline" class="w-full justify-between bg-background">
                  New item <.icon name="hero-arrow-right" class="size-4" />
                </.button>
              </.link>
            </div>
          </div>
        </aside>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true

  defp stat(assigns) do
    ~H"""
    <div class="rounded-lg border border-border p-4">
      <p class="text-2xs font-semibold tracking-wider text-faint-foreground uppercase">{@label}</p>
      
      <p class="mt-1.5 text-lg font-semibold tabular-nums">{@value}</p>
    </div>
    """
  end

  attr :entry, :any, required: true

  defp activity_entry(%{entry: {:invoice, invoice}} = assigns) do
    assigns = assign(assigns, :invoice, invoice)

    ~H"""
    <span class="flex size-8 shrink-0 items-center justify-center rounded-full bg-primary/10 text-primary">
      <.icon name="hero-document-text" class="size-4" />
    </span>

    <div class="min-w-0 flex-1">
      <p class="truncate text-sm">
        Raised
        <.link navigate={~p"/invoices/#{@invoice}"} class="font-medium hover:underline">
          {@invoice.invoice_no}
        </.link>
        
        <span :if={@invoice.customer} class="text-muted-foreground">
          for {@invoice.customer.name}
        </span>
      </p>
      
      <p class="text-xs text-tertiary-foreground">{ago(@invoice.inserted_at)}</p>
    </div>

    <span class="text-sm font-medium whitespace-nowrap tabular-nums">
      {money(Sales.net_total(@invoice))}
    </span>
    """
  end

  defp activity_entry(%{entry: {:customer, customer}} = assigns) do
    assigns = assign(assigns, :customer, customer)

    ~H"""
    <span class="flex size-8 shrink-0 items-center justify-center rounded-full bg-muted text-muted-foreground">
      <.icon name="hero-user-plus" class="size-4" />
    </span>

    <div class="min-w-0 flex-1">
      <p class="truncate text-sm">
        Added customer
        <.link navigate={~p"/customers/#{@customer}"} class="font-medium hover:underline">
          {@customer.name}
        </.link>
      </p>
      
      <p class="text-xs text-tertiary-foreground">{ago(@customer.inserted_at)}</p>
    </div>
    """
  end

  defp role_label(role),
    do: role |> RealinvoiceCloud.Accounts.Permissions.label() |> String.downcase()

  defp pluralise(1, word), do: word
  defp pluralise(_count, word), do: word <> "s"
end
