defmodule Workshop.Router do
  @moduledoc """
  The Workshop's routes in the host's router (docs/host.md, "The router"):

      import Workshop.Router

      workshop_routes(
        before: [:fetch_session, MyAppWeb.Plugs.CurrentUser],
        forgery: [:protect_from_forgery]
      )

  Call it at the top level of the router, not inside another `scope`. It
  defines two pipelines (`:workshop_agent`, `:workshop_people`) and two
  scopes under `config :workshop, :path` (default `/papi/workshop`):

    * `<path>/agent/*`: the agent's token door (`Workshop.Web.AgentDoor`),
      the upload slot, then the body. No session, no cookie, so no
      forgery protection.
    * `<path>/*`: the host's `before` plugs (whatever `c:Workshop.Host.reader/1`
      needs: a fetched session, the host's auth), then the Workshop's door
      (`Workshop.Web.Door`), then the host's `forgery` plugs, then the
      upload's minute and slot, then the body. The door asks before
      forgery protection, so a stranger gets the unknown answer, never a
      403 that would say the route exists.

  Each plug in `before` and `forgery` is an atom (a function plug in the
  router), a module, or `{plug, opts}`.
  """

  defmacro workshop_routes(opts \\ []) do
    before = Keyword.get(opts, :before, [])
    forgery = Keyword.get(opts, :forgery, [])

    quote do
      @workshop_path Application.compile_env(:workshop, :path, "/papi/workshop")

      pipeline :workshop_agent do
        plug Workshop.Web.AgentDoor
        plug Workshop.Web.Accepts
        # An upload's slot is taken after the token's door, before its body is read.
        plug Workshop.Web.Uploads, agent: true
        plug Workshop.Web.Body
      end

      pipeline :workshop_people do
        unquote_splicing(plugs(before))
        plug Workshop.Web.Door
        plug Workshop.Web.Accepts
        unquote_splicing(plugs(forgery))
        # An upload's minute and slot are spent before its body is read.
        plug Workshop.Web.Uploads
        plug Workshop.Web.Body
      end

      scope @workshop_path <> "/agent", alias: false do
        pipe_through :workshop_agent

        # Every agent route says which kinds of agent it admits
        # (`workshop_agent_kinds`: :both, :builder or :deployer).
        # `Workshop.Web.AgentDoor` admits a builder only where it says
        # :both or :builder; anything else, a route marked :deployer or not
        # marked at all, is the deployer's alone, refused to a builder
        # before its body is read. The handlers ask again.
        get "/whoami", Workshop.Web.AgentController, :whoami,
          private: %{workshop_agent_kinds: :both}

        get "/inbox", Workshop.Web.AgentController, :inbox,
          private: %{workshop_agent_kinds: :both}

        post "/messages", Workshop.Web.AgentController, :post_message,
          private: %{workshop_files: true, workshop_agent_kinds: :both}

        post "/approvals", Workshop.Web.AgentController, :approval,
          private: %{workshop_files: true, workshop_agent_kinds: :deployer}

        put "/status", Workshop.Web.AgentController, :status,
          private: %{workshop_agent_kinds: :both}

        get "/threads", Workshop.Web.AgentController, :threads,
          private: %{workshop_agent_kinds: :both}

        get "/threads/:id", Workshop.Web.AgentController, :thread,
          private: %{workshop_agent_kinds: :both}

        post "/threads/:id/title", Workshop.Web.AgentController, :rename,
          private: %{workshop_agent_kinds: :both}

        get "/files/:id", Workshop.Web.AgentController, :file,
          private: %{workshop_agent_kinds: :both}

        post "/handover", Workshop.Web.AgentController, :handover,
          private: %{workshop_agent_kinds: :builder}

        get "/approvals/:id", Workshop.Web.AgentController, :card,
          private: %{workshop_agent_kinds: :deployer}

        post "/approvals/:id/spend", Workshop.Web.AgentController, :spend,
          private: %{workshop_agent_kinds: :deployer}

        post "/approvals/:id/withdraw", Workshop.Web.AgentController, :withdraw,
          private: %{workshop_agent_kinds: :deployer}

        post "/forms", Workshop.Web.AgentController, :ask, private: %{workshop_agent_kinds: :both}

        post "/forms/:id/withdraw", Workshop.Web.AgentController, :withdraw_form,
          private: %{workshop_agent_kinds: :both}

        get "/releases", Workshop.Web.AgentController, :releases,
          private: %{workshop_agent_kinds: :both}

        post "/releases", Workshop.Web.AgentController, :post_release,
          private: %{workshop_agent_kinds: :deployer}

        # Docs (docs/workshop.md, "Docs"): both kinds read and write.
        get "/orientation", Workshop.Web.DocsController, :orientation,
          private: %{workshop_agent_kinds: :both}

        get "/docs", Workshop.Web.DocsController, :list, private: %{workshop_agent_kinds: :both}

        post "/docs", Workshop.Web.DocsController, :create,
          private: %{workshop_agent_kinds: :both}

        get "/docs/:slug", Workshop.Web.DocsController, :show,
          private: %{workshop_agent_kinds: :both}

        get "/docs/:slug/history", Workshop.Web.DocsController, :history,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug", Workshop.Web.DocsController, :save,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug/edit", Workshop.Web.DocsController, :edit,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug/restore", Workshop.Web.DocsController, :restore,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug/questions", Workshop.Web.DocsController, :questions,
          private: %{workshop_agent_kinds: :both}

        get "/doc-questions", Workshop.Web.DocsController, :question_search,
          private: %{workshop_agent_kinds: :both}

        get "/doc-links", Workshop.Web.DocsController, :links,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug/delete", Workshop.Web.DocsController, :delete,
          private: %{workshop_agent_kinds: :both}

        post "/docs/:slug/undelete", Workshop.Web.DocsController, :undelete,
          private: %{workshop_agent_kinds: :both}

        get "/doc-tags", Workshop.Web.DocsController, :tags,
          private: %{workshop_agent_kinds: :both}

        post "/doc-tags", Workshop.Web.DocsController, :create_tag,
          private: %{workshop_agent_kinds: :both}

        post "/doc-tags/:slug", Workshop.Web.DocsController, :update_tag,
          private: %{workshop_agent_kinds: :both}

        post "/doc-tags/:slug/delete", Workshop.Web.DocsController, :delete_tag,
          private: %{workshop_agent_kinds: :both}

        # Saved views and the board (docs/workshop.md, "Views"): both kinds.
        get "/docs-board", Workshop.Web.DocsController, :board,
          private: %{workshop_agent_kinds: :both}

        get "/doc-views", Workshop.Web.DocsController, :views,
          private: %{workshop_agent_kinds: :both}

        post "/doc-views", Workshop.Web.DocsController, :create_view,
          private: %{workshop_agent_kinds: :both}

        post "/doc-views/:slug", Workshop.Web.DocsController, :update_view,
          private: %{workshop_agent_kinds: :both}

        post "/doc-views/:slug/delete", Workshop.Web.DocsController, :delete_view,
          private: %{workshop_agent_kinds: :both}

        # Saved queries (docs/workshop.md, "Queries"): both kinds.
        get "/queries", Workshop.Web.QueriesController, :list,
          private: %{workshop_agent_kinds: :both}

        post "/queries", Workshop.Web.QueriesController, :create,
          private: %{workshop_agent_kinds: :both}

        get "/queries/:name", Workshop.Web.QueriesController, :show,
          private: %{workshop_agent_kinds: :both}

        get "/queries/:name/history", Workshop.Web.QueriesController, :history,
          private: %{workshop_agent_kinds: :both}

        get "/queries/:name/docs", Workshop.Web.QueriesController, :docs,
          private: %{workshop_agent_kinds: :both}

        post "/queries/:name", Workshop.Web.QueriesController, :save,
          private: %{workshop_agent_kinds: :both}

        post "/queries/:name/restore", Workshop.Web.QueriesController, :restore,
          private: %{workshop_agent_kinds: :both}

        post "/queries/:name/delete", Workshop.Web.QueriesController, :delete,
          private: %{workshop_agent_kinds: :both}

        post "/queries/:name/undelete", Workshop.Web.QueriesController, :undelete,
          private: %{workshop_agent_kinds: :both}

        post "/queries/:name/run", Workshop.Web.QueriesController, :run,
          private: %{workshop_agent_kinds: :both}
      end

      scope @workshop_path, alias: false do
        pipe_through :workshop_people

        get "/", Workshop.Web.PeopleController, :index

        post "/threads", Workshop.Web.PeopleController, :create, private: %{workshop_files: true}

        get "/threads/:id", Workshop.Web.PeopleController, :show

        post "/threads/:id/messages", Workshop.Web.PeopleController, :post_message,
          private: %{workshop_files: true}

        post "/threads/:id/title", Workshop.Web.PeopleController, :rename
        post "/threads/:id/archive", Workshop.Web.PeopleController, :archive
        post "/threads/:id/unarchive", Workshop.Web.PeopleController, :unarchive
        post "/threads/:id/read", Workshop.Web.PeopleController, :read
        post "/threads/:id/forms/:form_id/answer", Workshop.Web.PeopleController, :answer_form
        post "/threads/:id/pin", Workshop.Web.PeopleController, :pin
        post "/threads/:id/unpin", Workshop.Web.PeopleController, :unpin
        post "/messages/:id/answer", Workshop.Web.PeopleController, :answer
        post "/messages/:id/react", Workshop.Web.PeopleController, :react
        get "/files/:id", Workshop.Web.PeopleController, :file
        get "/releases", Workshop.Web.PeopleController, :releases
        get "/bell", Workshop.Web.PeopleController, :bell
        post "/bell/read", Workshop.Web.PeopleController, :bell_read
        get "/agents", Workshop.Web.PeopleController, :agents
        post "/agents/mine", Workshop.Web.PeopleController, :agent_mine
        post "/agents/mine/revoke", Workshop.Web.PeopleController, :agent_revoke_mine
        post "/agents/requests", Workshop.Web.PeopleController, :agent_ask
        post "/agents/requests/:id/approve", Workshop.Web.PeopleController, :agent_approve
        post "/agents/requests/:id/decline", Workshop.Web.PeopleController, :agent_decline
        post "/agents/requests/:id/cancel", Workshop.Web.PeopleController, :agent_cancel
        post "/agents/reveal", Workshop.Web.PeopleController, :agent_reveal
        post "/agents/route", Workshop.Web.PeopleController, :agent_route
        post "/agents/:id/revoke", Workshop.Web.PeopleController, :agent_revoke
        post "/threads/:id/agent", Workshop.Web.PeopleController, :move
        get "/telegram", Workshop.Web.PeopleController, :telegram
        post "/telegram/token", Workshop.Web.PeopleController, :telegram_token
        post "/telegram/code", Workshop.Web.PeopleController, :telegram_code
        post "/telegram/check", Workshop.Web.PeopleController, :telegram_check
        post "/telegram/settings", Workshop.Web.PeopleController, :telegram_settings
        post "/telegram/remove", Workshop.Web.PeopleController, :telegram_remove
        get "/docs", Workshop.Web.DocsController, :list
        post "/docs", Workshop.Web.DocsController, :create
        get "/docs/:slug", Workshop.Web.DocsController, :show
        get "/docs/:slug/history", Workshop.Web.DocsController, :history
        post "/docs/:slug", Workshop.Web.DocsController, :save
        post "/docs/:slug/edit", Workshop.Web.DocsController, :edit
        post "/docs/:slug/restore", Workshop.Web.DocsController, :restore
        post "/docs/:slug/questions", Workshop.Web.DocsController, :questions
        get "/doc-questions", Workshop.Web.DocsController, :question_search
        get "/doc-links", Workshop.Web.DocsController, :links
        post "/docs/:slug/delete", Workshop.Web.DocsController, :delete
        post "/docs/:slug/undelete", Workshop.Web.DocsController, :undelete
        get "/doc-tags", Workshop.Web.DocsController, :tags
        post "/doc-tags", Workshop.Web.DocsController, :create_tag
        post "/doc-tags/:slug", Workshop.Web.DocsController, :update_tag
        post "/doc-tags/:slug/delete", Workshop.Web.DocsController, :delete_tag
        get "/docs-board", Workshop.Web.DocsController, :board
        get "/doc-views", Workshop.Web.DocsController, :views
        post "/doc-views", Workshop.Web.DocsController, :create_view
        post "/doc-views/:slug", Workshop.Web.DocsController, :update_view
        post "/doc-views/:slug/delete", Workshop.Web.DocsController, :delete_view
        get "/queries", Workshop.Web.QueriesController, :list
        post "/queries", Workshop.Web.QueriesController, :create
        get "/queries/:name", Workshop.Web.QueriesController, :show
        get "/queries/:name/history", Workshop.Web.QueriesController, :history
        get "/queries/:name/docs", Workshop.Web.QueriesController, :docs
        post "/queries/:name", Workshop.Web.QueriesController, :save
        post "/queries/:name/restore", Workshop.Web.QueriesController, :restore
        post "/queries/:name/delete", Workshop.Web.QueriesController, :delete
        post "/queries/:name/undelete", Workshop.Web.QueriesController, :undelete
        post "/queries/:name/run", Workshop.Web.QueriesController, :run
        get "/skills", Workshop.Web.SkillsController, :list
        get "/skills/:name", Workshop.Web.SkillsController, :show
      end
    end
  end

  @doc false
  def plugs(specs) do
    Enum.map(specs, fn
      {plug, plug_opts} -> quote(do: plug(unquote(plug), unquote(plug_opts)))
      plug -> quote(do: plug(unquote(plug)))
    end)
  end
end
