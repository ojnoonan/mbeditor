'use strict';

// DatabasePanel — read-only Postgres structure. Fetches on mount; each object
// opens as a read-only SQL tab. Nothing here sends SQL or changes anything.
var DB_KINDS = [
  ['table', 'Tables'], ['view', 'Views'], ['materialized_view', 'Materialized views'],
  ['enum', 'Enums'], ['composite', 'Composite types'], ['domain', 'Domains']
];

function DatabasePanel(props) {
  var _data = React.useState(null);
  var data = _data[0], setData = _data[1];
  var _error = React.useState(null);
  var error = _error[0], setError = _error[1];
  var _filter = React.useState('');
  var filter = _filter[0], setFilter = _filter[1];
  var _col = VirtualRows.useCollapsed();
  var collapsed = _col[0], toggle = _col[1];

  var load = function load() {
    setError(null);
    FileService.getDbStructure().then(function (res) {
      if (res.ok) setData(res.objects); else { setData(null); setError(res.error); }
    }).catch(function (err) {
      setData(null);
      setError((err.response && err.response.data && err.response.data.error) || err.message);
    });
  };

  React.useEffect(function () { load(); }, []);

  var needle = filter.trim().toLowerCase();
  var rows = [];
  if (data) {
    DB_KINDS.forEach(function (k) {
      var items = data.filter(function (o) {
        return o.kind === k[0] && (!needle || (o.schema + '.' + o.name).toLowerCase().indexOf(needle) !== -1);
      });
      if (items.length === 0) return;
      rows.push({ type: 'group', key: 'g:' + k[0], id: k[0], label: k[1], count: items.length });
      if (collapsed[k[0]]) return;
      var bySchema = {};
      items.forEach(function (o) { (bySchema[o.schema] = bySchema[o.schema] || []).push(o); });
      var schemas = Object.keys(bySchema);
      if (schemas.length === 1) {
        items.forEach(function (o) { rows.push({ type: 'object', key: o.kind + ':' + o.schema + '.' + o.name, o: o }); });
        return;
      }
      schemas.forEach(function (schema) {
        var id = k[0] + ':' + schema;
        rows.push({ type: 'group', key: 'g:' + id, id: id, label: schema, count: bySchema[schema].length, nested: true });
        if (!collapsed[id]) bySchema[schema].forEach(function (o) { rows.push({ type: 'object', key: o.kind + ':' + o.schema + '.' + o.name, o: o, nested: true }); });
      });
    });
  }

  var renderRow = function renderRow(row, style) {
    if (row.type === 'group') {
      return VirtualRows.groupHeader({
        label: row.label, count: row.count, collapsed: !!collapsed[row.id],
        onToggle: function () { toggle(row.id); }
      }, row.nested ? Object.assign({}, style, { paddingLeft: 20 }) : style);
    }
    var o = row.o;
    return React.createElement('div', {
      className: 'search-result-item', style: row.nested ? Object.assign({}, style, { paddingLeft: 36 }) : style,
      title: o.schema + '.' + o.name,
      onClick: function () { props.onOpenObject(o); }
    },
      React.createElement('span', { className: 'search-result-text' }, row.nested || o.schema === 'public' ? o.name : o.schema + '.' + o.name)
    );
  };

  var body;
  if (error) body = React.createElement('div', { className: 'rails-panel-empty' }, error);
  else if (!data) body = React.createElement('div', { className: 'rails-panel-loading' }, 'Loading…');
  else if (rows.length === 0) body = React.createElement('div', { className: 'rails-panel-empty' }, 'No objects.');
  else body = React.createElement(VirtualRows, { rows: rows, renderRow: renderRow });

  return React.createElement('div', { className: 'rails-panel' },
    React.createElement('div', { className: 'search-input-shell' },
      React.createElement('input', {
        className: 'search-input',
        placeholder: 'Filter objects…',
        value: filter,
        onChange: function (e) { setFilter(e.target.value); }
      }),
      React.createElement('div', { className: 'search-input-adornments' },
        React.createElement('button', {
          type: 'button', className: 'search-adornment-btn', title: 'Refresh', onClick: load
        }, React.createElement('i', { className: 'codicon codicon-sync' }))
      )
    ),
    body
  );
}

window.DatabasePanel = DatabasePanel;
