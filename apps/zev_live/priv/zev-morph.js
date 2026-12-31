/* Reconcile the children of a live region. The live client owns drafts,
 * focus, selection, scroll, and composition; this module owns DOM identity. */
(() => {
  'use strict';
  const HTML = 'http://www.w3.org/1999/xhtml';
  const SVG = 'http://www.w3.org/2000/svg';
  const element = (node) => node.nodeType === 1;
  const html = (node, name) => element(node) && node.namespaceURI === HTML && node.localName === name;
  const children = (node) => html(node, 'template') ? node.content : node;
  const key = (node) => node && element(node) ? Element.prototype.getAttribute.call(node, 'id') : null;
  const script = (node) => element(node) && node.localName === 'script' &&
    (node.namespaceURI === HTML || node.namespaceURI === SVG);

  function formIdentity(node) {
    // Detached render fragments may not resolve an explicit form association.
    // An explicit empty form attribute still overrides an enclosing form.
    if (node.hasAttribute('form')) return node.getAttribute('form') || null;
    return key(node.form || node.closest('form')) || null;
  }

  function compatible(left, right) {
    if (left.nodeType !== right.nodeType) return false;
    if (!element(left)) return true;
    // Even an existing empty script can execute when text is added. Script
    // nodes are the identity exception: every render gets an inert shell.
    if (script(left)) return false;
    if (left.namespaceURI !== right.namespaceURI || left.localName !== right.localName) return false;
    // A reused control must still represent the same field. In particular,
    // changing a file input's identity must discard its previous selection.
    if (!html(left, 'input')) return true;
    const owner = formIdentity(left);
    return left.type === right.type && left.name === right.name &&
      owner === formIdentity(right) &&
      // A file selection belongs to its original form. Without a stable form
      // ID (or an actual original owner), conservatively replace the input.
      (left.type !== 'file' || (!!left.form && !!owner));
  }

  function uniqueIds(root) {
    const ids = new Map();
    function visit(parent) {
      // A selector doesn't enter template content. Include each template
      // itself, then visit its separate fragment with the same ID map.
      for (const node of parent.querySelectorAll('[id],template')) {
        const id = key(node);
        if (id) ids.set(id, ids.has(id) ? null : node);
        if (html(node, 'template')) visit(node.content);
      }
    }
    visit(root);
    return ids;
  }

  function attributes(node, target) {
    // Identical attribute sets need neither a snapshot nor a removal pass.
    const attrs = target.attributes;
    if (node.attributes.length === attrs.length) {
      let i = 0;
      for (; i < attrs.length; i++) {
        const attr = attrs[i];
        const old = node.getAttributeNodeNS(attr.namespaceURI, attr.localName);
        if (!old || old.value !== attr.value || old.name !== attr.name) break;
      }
      if (i === attrs.length) return;
    }
    for (const attr of [...node.attributes]) {
      if (!target.hasAttributeNS(attr.namespaceURI, attr.localName)) {
        node.removeAttributeNS(attr.namespaceURI, attr.localName);
      }
    }
    for (const attr of attrs) {
      const previous = node.getAttributeNodeNS(attr.namespaceURI, attr.localName);
      if (!previous || previous.value !== attr.value || previous.name !== attr.name) {
        node.setAttributeNS(attr.namespaceURI, attr.name, attr.value);
      }
    }
  }

  function fresh(target, document) {
    if (script(target)) {
      // Fragment parsing outside a template marks these nonempty scripts as
      // already started. Cloning a template's scripts does NOT provide that
      // guarantee. Keep even JSON script blocks, without executing render code.
      const holder = document.createElement('div');
      holder.innerHTML = target.namespaceURI === SVG
        ? '<svg><script>/* inert */</script></svg>' : '<script>/* inert */</script>';
      const script = target.namespaceURI === SVG ? holder.firstChild.firstChild : holder.firstChild;
      script.textContent = '';
      return script;
    }
    return target.cloneNode(false);
  }

  // Detaching a sibling can reload a frame, close an overlay or run an
  // application's lifecycle hooks. Leave those siblings in place.
  function movable(node, scroll) {
    if (!element(node)) return true;
    if (node.localName.includes('-') || node.shadowRoot ||
        Element.prototype.matches.call(node, 'iframe,object,embed,audio,video,dialog,[popover],[is],script,style,link')) {
      return false;
    }
    // Live already restores elements with IDs. Reconnecting a sibling can
    // also reset an anonymous scroll container anywhere inside that sibling.
    if (!key(node) && (node.scrollTop || node.scrollLeft)) {
      scroll.push([node, node.scrollTop, node.scrollLeft]);
    }
    for (const child of node.childNodes) if (!movable(child, scroll)) return false;
    return true;
  }

  // Without moveBefore, reconnecting the active field can cause WebKit
  // to scroll to its selection a frame after Live has restored the scroll.
  // When moving earlier within a list, shift the intervening siblings instead.
  function moveAround(parent, cursor, node) {
    const scroll = [];
    for (let sibling = cursor; sibling !== node; sibling = sibling.nextSibling) {
      if (!sibling || !movable(sibling, scroll)) return parent.insertBefore(node, cursor);
    }
    const end = node.nextSibling;
    while (cursor !== node) {
      const next = cursor.nextSibling;
      parent.insertBefore(cursor, end);
      cursor = next;
    }
    for (const [element, top, left] of scroll) {
      element.scrollTop = top;
      element.scrollLeft = left;
    }
  }

  function patch(content, fragment) {
    const previous = uniqueIds(content);
    const next = uniqueIds(fragment);
    const matches = new Map();
    for (const [id, target] of next) {
      const node = previous.get(id);
      if (node && target && compatible(node, target)) matches.set(target, node);
    }
    const controls = [];
    const leftovers = [];
    const active = content.ownerDocument.activeElement;
    const field = active && next.get(key(active));
    const focused = field && matches.get(field) === active &&
      !Element.prototype.closest.call(active, 'dialog,[popover]');

    function update(node, target) {
      if (!element(target)) {
        if (node.nodeValue !== target.nodeValue) node.nodeValue = target.nodeValue;
        return;
      }
      attributes(node, target);
      reconcile(children(node), children(target));
      if (node.namespaceURI === HTML &&
          (node.localName === 'input' || node.localName === 'textarea' || node.localName === 'select')) {
        controls.push([node, target]);
      }
    }

    // A single departing keyed sibling should not force the whole tail
    // to move. Leave duplicates and same-parent reorders to the usual path.
    function departing(node, targetParent) {
      const id = key(node);
      if (!id) return false;
      const destination = next.get(id);
      return destination === undefined || (destination && matches.get(destination) === node &&
        Reflect.get(Node.prototype, 'parentNode', destination) !== targetParent);
    }

    function reconcile(parent, targetParent) {
      let cursor = parent.firstChild;
      const targets = targetParent.childNodes;
      for (let i = 0; i < targets.length; i++) {
        const target = targets[i];
        let node = matches.get(target);
        if (!node && !key(target)) {
          // Unkeyed nodes have local, ordered identity. Never consume an ID
          // belonging to a later sibling or to another branch of the render.
          for (let candidate = cursor; candidate; candidate = candidate.nextSibling) {
            if (!key(candidate) && compatible(candidate, target)) { node = candidate; break; }
          }
        }
        if (!node) node = fresh(target, content.ownerDocument);
        if (node !== cursor && cursor &&
            node === Reflect.get(Node.prototype, 'nextSibling', cursor) && departing(cursor, targetParent)) {
          // A later branch can still claim this node or its descendants.
          leftovers.push([parent, cursor]);
          cursor = node;
        }
        if (node !== cursor) {
          // Moving within one tree preserves focus, selection and the top layer.
          if (node.parentNode && typeof parent.moveBefore === 'function' &&
              node.getRootNode() === parent.getRootNode()) {
            parent.moveBefore(node, cursor);
          } else if (focused && node.parentNode === parent &&
              Node.prototype.contains.call(node, active) && Node.prototype.contains.call(target, field)) {
            moveAround(parent, cursor, node);
          } else {
            parent.insertBefore(node, cursor);
          }
        }
        update(node, target);
        cursor = node.nextSibling;
      }
      // A later branch can still move a keyed descendant out of this wrapper.
      // Detaching it now would lose the state that moveBefore preserves.
      while (cursor) {
        const removed = cursor;
        cursor = cursor.nextSibling;
        if (typeof parent.moveBefore === 'function') leftovers.push([parent, removed]);
        else parent.removeChild(removed);
      }
    }

    reconcile(content, fragment);
    for (const [parent, node] of leftovers) {
      if (node.parentNode === parent) parent.removeChild(node);
    }
    // DOM insertion, option removal, and radio groups can change live control
    // properties. Apply the target's state only after the whole tree is placed.
    for (const [node, target] of controls) {
      if (html(node, 'input')) {
        if (node.type !== 'file' && node.value !== target.value) node.value = target.value;
        node.checked = target.checked;
        node.indeterminate = target.indeterminate;
      } else if (html(node, 'textarea')) {
        if (node.value !== target.value) node.value = target.value;
      } else if (html(node, 'select')) {
        for (let index = 0; index < node.options.length; index++) {
          node.options[index].selected = target.options[index].selected;
        }
        if (!node.multiple) node.selectedIndex = target.selectedIndex;
      }
    }
  }

  globalThis.ZevMorph = { patch };
})();
