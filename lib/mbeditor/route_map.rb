# frozen_string_literal: true

module Mbeditor
  # Single source of truth for the engine's routes.
  #
  # Both the engine's own route set (config/routes.rb via
  # Mbeditor::Engine.routes.draw) and the (later) private, isolated route set
  # draw from this same proc, so the two can never drift apart.
  ROUTE_MAP = proc do
    root to: 'editors#index'

    get    'ping',            to: 'editors#ping'
    get    'workspace',       to: 'editors#workspace'
    get    'files',           to: 'editors#files'
    get    'file',            to: 'editors#show'
    get    'raw',             to: 'editors#raw'
    get    'archive',         to: 'editors#archive'
    post   'ai_bundle',       to: 'editors#ai_bundle'
    get    'ai_selection',    to: 'editors#ai_selection'
    post   'ai_selection',    to: 'editors#save_ai_selection'
    get    'ai_queue',        to: 'editors#ai_queue'
    post   'ai_queue',        to: 'editors#save_ai_queue'
    get    'ai_thread',       to: 'editors#ai_thread'
    post   'ai_thread',       to: 'editors#save_ai_thread'
    get    'ai_threads',      to: 'editors#ai_threads'
    post   'ai_threads',      to: 'editors#archive_ai_thread'
    post   'ai_threads/:id/restore', to: 'editors#restore_ai_thread'
    get    'ai_prompt',       to: 'editors#ai_prompt'
    post   'ai_prompt',       to: 'editors#save_ai_prompt'
    post   'apply_patch',     to: 'editors#apply_patch'
    post   'file',            to: 'editors#save'
    post   'create_file',     to: 'editors#create_file'
    post   'create_dir',      to: 'editors#create_dir'
    post   'import',          to: 'editors#import'
    patch  'rename',          to: 'editors#rename'
    delete 'delete',          to: 'editors#destroy_path'
    get    'state',           to: 'editors#state'
    post   'state',           to: 'editors#save_state'
    get    'branch_state',    to: 'editors#branch_state'
    post   'branch_state',    to: 'editors#save_branch_state'
    post   'prune_branch_states', to: 'editors#prune_branch_states'
    get  'file_history', to: 'editors#file_history'
    post 'file_history', to: 'editors#save_file_history'
    get    'search',          to: 'editors#search'
    post   'replace_in_files', to: 'editors#replace_in_files'
    get    'definition',      to: 'editors#definition'
    get    'js_definition',   to: 'editors#js_definition'
    get    'js_members',      to: 'editors#js_members'
    get    'js_globals',      to: 'editors#js_globals'
    get    'js_program',      to: 'editors#js_program'
    get    'component_sources', to: 'editors#component_sources'
    post   'ruby_lsp',        to: 'editors#ruby_lsp'
  post   'ruby_rename',     to: 'editors#ruby_rename'
  post   'ruby_methods',    to: 'editors#ruby_methods'
  get    'model_graph',     to: 'editors#model_graph'
  get    'exceptions',      to: 'editors#exceptions'
  delete 'exceptions',      to: 'editors#clear_exceptions'
    get    'audit_log',       to: 'editors#audit_log'
    post   'audit_log',       to: 'editors#ingest_audit_log'
    delete 'audit_log',       to: 'editors#clear_audit_log'
    get    'module_members',  to: 'editors#module_members'
    get    'file_includes',   to: 'editors#file_includes'
    get    'client_config',   to: 'editors#client_config'
    get    'related_files',   to: 'editors#related_files'
    get    'model_schema',    to: 'editors#model_schema'
    get    'routes',          to: 'editors#routes'
    get    'all_routes',      to: 'editors#all_routes'
    get    'migrations',      to: 'editors#migrations'
    get    'db_structure',    to: 'editors#db_structure'
    get    'unused_methods',  to: 'editors#unused_methods'
    get    'changelog',       to: 'editors#changelog'
    get    'git_info',        to: 'editors#git_info'
    get    'git_status',      to: 'editors#git_status'
    get    'manifest.webmanifest',            to: 'editors#pwa_manifest',   format: false
    get    'sw.js',                           to: 'editors#pwa_sw',         format: false
    get    'mbeditor-icon.svg',               to: 'editors#pwa_icon',       format: false
    get    'monaco-editor/*asset_path',       to: 'editors#monaco_asset', format: false
    get    'assets/*path',                    to: 'assets#show',          format: false
    post   'lint',            to: 'editors#lint'
    post   'quick_fix',       to: 'editors#quick_fix'
    post   'format',          to: 'editors#format_file'
    post   'rubocop',         to: 'editors#rubocop_run'
    # Named explicitly: the default name `test` generates test_path/test_url,
    # which Minitest runs as tests in any test that mixes in the url_helpers.
    post   'test',            to: 'editors#run_test', as: :run_test
    get    'logs/tail',       to: 'logs#tail'

    # ── Git & Code Review ──────────────────────────────────────────────────────
    get 'git/diff',           to: 'git#diff'
    get 'git/blame',          to: 'git#blame'
    get 'git/line_diff',      to: 'git#line_diff'
    get 'git/file_history',   to: 'git#file_history'
    get 'git/commit_detail',  to: 'git#commit_detail'
    get 'git/combined_diff',  to: 'git#combined_diff'

    # Redmine integration (enabled via config.mbeditor.redmine_enabled)
    get 'redmine/issue/:id', to: 'git#redmine_issue', as: :redmine_issue
  end
end
