var MbeditorFileIcon = (function () {
  function getFileIcon(name) {
    var value = String(name || '');
    var lower = value.toLowerCase();
    var parts = lower.split('.');
    var ext = parts.length > 1 ? parts.pop() : '';

    if (lower === 'gemfile' || ext === 'gemspec' || ext === 'lock') return 'codicon codicon-ruby ruby-icon';
    if (ext === 'rb' || ext === 'rake' || lower === 'rakefile') return 'codicon codicon-ruby ruby-icon';
    if (ext === 'jsx' || lower.endsWith('.js.jsx')) return 'codicon codicon-symbol-misc react-icon';
    if (ext === 'js' || ext === 'mjs' || ext === 'cjs') return 'codicon codicon-file-code js-icon';
    if (ext === 'ts' || ext === 'tsx') return 'codicon codicon-code typescript-icon';
    if (ext === 'html' || ext === 'htm') return 'codicon codicon-code html-icon';
    if (ext === 'erb') return 'codicon codicon-code erb-icon';
    if (ext === 'css' || ext === 'scss' || ext === 'sass') return 'codicon codicon-symbol-color css-icon';
    if (['png', 'jpg', 'jpeg', 'gif', 'svg', 'ico', 'webp', 'bmp', 'avif'].includes(ext)) return 'codicon codicon-file-media image-icon';
    if (ext === 'json') return 'codicon codicon-code json-icon';
    if (ext === 'md' || ext === 'txt') return 'codicon codicon-file-text md-icon';
    if (ext === 'yml' || ext === 'yaml') return 'codicon codicon-settings yml-icon';
    if (ext === 'sh' || ext === 'bash' || ext === 'zsh') return 'codicon codicon-terminal shell-icon';
    if (ext === 'pdf') return 'codicon codicon-file-pdf pdf-icon';

    return 'codicon codicon-file-code';
  }

  return { getFileIcon: getFileIcon };
})();

window.MbeditorFileIcon = MbeditorFileIcon;
window.getFileIcon = window.getFileIcon || MbeditorFileIcon.getFileIcon;