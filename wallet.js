'use strict';

/* TESTE — comptes internes et transferts entre numéros TESTE.
   Aucun paiement bancaire ou Mobile Money réel n'est exécuté. */
(() => {
  const $ = id => document.getElementById(id);
  const SUPABASE_URL = 'https://dswomwtdeuuhojchyykd.supabase.co';
  const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_6jAEkzvYz-zvFBeDYn0R8Q_-2kFU9Nc';
  let client = null;
  let currentUser = null;
  let profile = null;
  let balances = { USD: 0, CDF: 0 };
  let transfers = [];
  let rate = 2850;
  let cardOrders = [];
  let recipientMatch = null;
  let pendingIdempotencyKey = null;
  let pendingMobileIdempotencyKey = null;
  let scanner = null;
  let hiddenBalance = false;
  let channel = null;

  const toastMessage = message => {
    const el = $('toast');
    if (el) {
      el.textContent = message;
      el.classList.add('show');
      window.clearTimeout(el._testeTimer);
      el._testeTimer = window.setTimeout(() => el.classList.remove('show'), 2800);
    }
  };
  const setText = (id, value) => {
    const el = $(id);
    if (el) el.textContent = value == null ? '' : String(value);
  };
  const normalizeAccount = value => String(value || '').replace(/\s+/g, '');
  const formatAccount = value => {
    const digits = normalizeAccount(value);
    return digits.length === 8 ? digits.match(/.{1,2}/g).join(' ') : digits;
  };
  const money = (minor, currency) => {
    const value = Number(minor || 0);
    return currency === 'USD'
      ? '$ ' + (value / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
      : Math.round(value).toLocaleString('fr-FR') + ' CDF';
  };
  const majorMoney = (major, currency) => currency === 'USD'
    ? '$ ' + Number(major).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
    : Math.round(Number(major)).toLocaleString('fr-FR') + ' CDF';
  const makeIdempotencyKey = () => {
    if (window.crypto?.randomUUID) return window.crypto.randomUUID();
    const bytes = new Uint8Array(16);
    window.crypto.getRandomValues(bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return [...bytes].map((b, i) => ([4, 6, 8, 10].includes(i) ? '-' : '') + b.toString(16).padStart(2, '0')).join('');
  };

  function setReceiveAccount() {
    const account = profile?.account_id;
    const display = formatAccount(account || '');
    const block = $('receive')?.querySelector('.receive-code');
    if (block) {
      const spans = block.querySelectorAll('span');
      if (spans[0]) spans[0].textContent = 'VOTRE NUMÉRO DE COMPTE';
      if (spans[1]) spans[1].textContent = 'À communiquer pour recevoir un transfert TESTE';
      const strong = block.querySelector('strong');
      if (strong) strong.textContent = display || '—';
    }
    const qr = $('receiveQr');
    if (qr && window.QRCode && account) {
      qr.replaceChildren();
      new QRCode(qr, {
        text: 'TESTE:' + account,
        width: 190,
        height: 190,
        colorDark: '#10251e',
        colorLight: '#ffffff',
        correctLevel: QRCode.CorrectLevel.M
      });
    }
    const copy = $('copyReceiveId');
    if (copy) copy.textContent = 'Copier mon numéro de compte';
  }

  function setCard() {
    const account = formatAccount(profile?.account_id || '');
    setText('cardOwner', profile?.full_name || 'Titulaire TESTE');
    setText('cardAccountNumber', account || '—');
    const qr = $('cardQr');
    if (qr && window.QRCode && profile?.account_id) {
      qr.replaceChildren();
      new QRCode(qr, {
        text: 'TESTE:' + profile.account_id,
        width: 88,
        height: 88,
        colorDark: '#10251e',
        colorLight: '#ffffff',
        correctLevel: QRCode.CorrectLevel.M
      });
    }
  }

  function renderBalances() {
    const usd = Number(balances.USD || 0);
    const cdf = Number(balances.CDF || 0);
    const balance = $('balance');
    if (balance) balance.textContent = hiddenBalance ? '••••••' : money(usd, 'USD');
    const values = document.querySelectorAll('.currency-value');
    if (values[0]) values[0].textContent = money(usd, 'USD');
    if (values[1]) values[1].textContent = money(cdf, 'CDF');
    const cards = document.querySelectorAll('#accounts .account-card strong');
    if (cards[0]) cards[0].textContent = money(usd, 'USD');
    if (cards[1]) cards[1].textContent = money(cdf, 'CDF');
    document.querySelectorAll('.account-foot').forEach(el => el.textContent = 'Solde disponible');
    document.querySelectorAll('[data-rate-display]').forEach(el => {
      el.textContent = Number(rate).toLocaleString('fr-FR');
    });
    updateSendConversion();
  }

  function updateSendConversion() {
    const amount = Number($('sendAmount')?.value || 0);
    const from = $('sendFrom')?.value || 'USD';
    const to = $('sendTo')?.value || 'CDF';
    const field = $('sendReceive');
    if (!field) return;
    let result = amount;
    if (from !== to) result = from === 'USD' ? amount * rate : amount / rate;
    field.value = majorMoney(result, to);
  }

  function renderHistory() {
    const build = (items, limit) => {
      const root = document.createElement('div');
      const shown = typeof limit === 'number' ? items.slice(0, limit) : items;
      if (!shown.length) {
        const empty = document.createElement('div');
        empty.className = 'history-empty';
        empty.textContent = 'Aucune opération pour le moment.';
        root.append(empty);
        return root;
      }
      let lastMonth = '';
      let monthBox = null;
      shown.forEach(item => {
        const incoming = item.recipient_id === currentUser.id;
        const date = new Date(item.created_at);
        const month = date.toLocaleDateString('fr-FR', { month: 'long', year: 'numeric' });
        if (limit === undefined && month !== lastMonth) {
          monthBox = document.createElement('section');
          monthBox.className = 'history-month';
          const heading = document.createElement('h3');
          heading.textContent = month;
          monthBox.append(heading);
          root.append(monthBox);
          lastMonth = month;
        }
        const parent = limit === undefined ? monthBox : root;
        const row = document.createElement('div');
        row.className = 'history-item ' + (incoming ? 'incoming' : 'outgoing');
        const icon = document.createElement('div');
        icon.className = 'history-icon';
        icon.textContent = incoming ? '↙' : '↗';
        const main = document.createElement('div');
        main.className = 'history-main';
        const title = document.createElement('strong');
        const other = incoming ? (item.sender_name || item.sender_account) : (item.recipient_name || item.recipient_account);
        const otherId = incoming ? item.sender_id : item.recipient_id;
        title.append(document.createTextNode((incoming ? 'Reçu de ' : 'Envoyé à ') + (other || 'Compte TESTE')));
        if (otherId && certifiedUserIds.has(otherId)) title.append(createVerifiedBadge());
        const sub = document.createElement('span');
        sub.textContent = date.toLocaleString('fr-FR', { dateStyle: 'medium', timeStyle: 'short' }) + ' · TESTE';
        main.append(title, sub);
        const amount = document.createElement('div');
        amount.className = 'history-amount';
        const currency = incoming ? item.recipient_currency : item.sender_currency;
        const minor = incoming ? item.recipient_amount_minor : item.sender_amount_minor;
        amount.textContent = (incoming ? '+ ' : '− ') + money(minor, currency);
        const state = document.createElement('small');
        state.textContent = 'Effectué';
        amount.append(state);
        row.append(icon, main, amount);
        parent.append(row);
      });
      return root;
    };
    $('activityHistory')?.replaceChildren(build(transfers));
    $('homeTransactions')?.replaceChildren(build(transfers, 4));
  }

  const certifiedUserIds = new Set();
  function createVerifiedBadge() {
    const badge = document.createElement('span');
    badge.className = 'teste-verified-badge';
    badge.setAttribute('role', 'img');
    badge.setAttribute('aria-label', 'Compte certifié TESTE');
    badge.title = 'Compte certifié TESTE';
    badge.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12 1.8 14.7 4l3.5-.1 1.1 3.3 2.8 2.1-1.1 3.3 1.1 3.3-2.8 2.1-1.1 3.3-3.5-.1L12 21.8 9.3 19.6l-3.5.1-1.1-3.3-2.8-2.1L3 11l-1.1-3.3 2.8-2.1 1.1-3.3 3.5.1L12 1.8Zm-1.2 13.6 6-6-1.4-1.4-4.6 4.6-2.2-2.2-1.4 1.4 3.6 3.6Z"/></svg>';
    return badge;
  }
  function setVerifiedName(element, name, certified) {
    if (!element) return;
    element.replaceChildren(document.createTextNode(name || ''));
    if (certified) element.append(createVerifiedBadge());
  }
  async function refreshCertifiedAccounts(userIds) {
    const ids = [...new Set((userIds || []).filter(Boolean))];
    if (!ids.length || !client) return;
    const { data, error } = await client.rpc('teste_get_certified_user_ids', { p_user_ids: ids });
    if (error) { console.warn('TESTE certification badges:', error.message); return; }
    ids.forEach(id => certifiedUserIds.delete(id));
    (data || []).forEach(row => certifiedUserIds.add(typeof row === 'string' ? row : row.user_id));
  }
  function renderOwnVerifiedNames() {
    const certified = Boolean(currentUser && certifiedUserIds.has(currentUser.id));
    const name = profile?.full_name || currentUser?.user_metadata?.full_name || 'Utilisateur TESTE';
    setVerifiedName($('profileDisplayName'), name, certified);
    setVerifiedName($('cardOwner'), name, certified);
    setVerifiedName($('receiveOwnerName'), name, certified);
    window.TESTE_CURRENT_ACCOUNT_CERTIFIED = certified;
  }
  const badgeStyle = document.createElement('style');
  badgeStyle.textContent = '.teste-verified-badge{display:inline-flex;vertical-align:middle;align-items:center;justify-content:center;width:19px;height:19px;margin-left:6px;color:#168BFF;flex:0 0 auto;filter:drop-shadow(0 0 4px rgba(22,139,255,.75))}.teste-verified-badge svg{display:block;width:100%;height:100%;fill:currentColor}';
  document.head.append(badgeStyle);

  async function loadWallet() {
    if (!currentUser || !client) return;
    // Charger l'espace Super Admin indépendamment des autres données du portefeuille :
    // une erreur sur le profil, le solde ou la carte personnelle ne doit pas masquer les commandes.
    await loadCardOrderAdminRequests().catch(error => {
      console.error('TESTE admin card orders:', error);
    });
    const userId = currentUser.id;
    const [profileResult, walletResult, transferResult, rateResult] = await Promise.all([
      client.from('teste_profiles').select('account_id,full_name').eq('user_id', userId).single(),
      client.from('teste_wallets').select('currency,balance_minor').eq('user_id', userId),
      client.from('teste_transfers')
        .select('id,sender_id,recipient_id,sender_currency,recipient_currency,sender_amount_minor,recipient_amount_minor,sender_account,recipient_account,sender_name,recipient_name,created_at')
        .or('sender_id.eq.' + userId + ',recipient_id.eq.' + userId)
        .order('created_at', { ascending: false })
        .limit(60),
      client.rpc('teste_get_wallet_rate')
    ]);
    if (profileResult.error) throw profileResult.error;
    if (walletResult.error) throw walletResult.error;
    if (transferResult.error) throw transferResult.error;
    if (rateResult.error) throw rateResult.error;

    profile = profileResult.data;
    balances = { USD: 0, CDF: 0 };
    (walletResult.data || []).forEach(row => { balances[row.currency] = Number(row.balance_minor || 0); });
    transfers = transferResult.data || [];
    rate = Number(rateResult.data || 2850);
    await refreshCertifiedAccounts([userId, ...transfers.flatMap(item => [item.sender_id, item.recipient_id])]);

    setText('profileAccountLine', 'Compte TESTE · ' + formatAccount(profile.account_id));
    await loadRewards().catch(error => { console.warn('TESTE rewards:', error); setText('rewardBalance','Indisponible — exécutez la migration SQL.'); });
    setReceiveAccount();
    setCard();
    renderOwnVerifiedNames();
    renderBalances();
    renderHistory();
    await loadPhysicalCardOrders().catch(error => { console.warn('TESTE card orders:', error); setCardOrderMessage('Activez le service de commande avec le script SQL fourni.'); });
    await loadMobileRequests().catch(error => {
      console.warn('TESTE Mobile Money requests:', error);
      const list = $('mobileRequestList');
      if (list) list.textContent = 'Le service de demandes sera disponible après activation de la migration Supabase dédiée.';
      if ($('mobileAdminPanel')) $('mobileAdminPanel').hidden = true;
    });
    const name = profile.full_name || currentUser.user_metadata?.full_name || 'Utilisateur TESTE';
    const sendAccount = $('sendRecipientAccount');
    if (sendAccount) sendAccount.setAttribute('aria-label', 'Numéro de compte TESTE du bénéficiaire');
    const accountLabel = $('accounts')?.querySelector('.page-head p');
    if (accountLabel) accountLabel.textContent = 'Votre numéro personnel : ' + formatAccount(profile.account_id) + '. Soldes disponibles en USD et CDF.';
    setText('receiveOwnerName', name);
  }


  const cardOrderLabels = {
    pending: 'Demande reçue',
    reviewing: 'En vérification',
    approved: 'Approuvée',
    production: 'En préparation',
    shipped: 'Expédiée',
    delivered: 'Livrée',
    rejected: 'Refusée'
  };
  const activeCardOrderStatuses = ['pending','reviewing','approved','production','shipped'];

  function setCardOrderMessage(message) {
    const root = $('cardOrderList');
    if (!root) return;
    root.replaceChildren();
    const note = document.createElement('p');
    note.className = 'form-note';
    note.textContent = message;
    root.append(note);
  }

  function renderCardOrders() {
    const root = $('cardOrderList');
    const button = $('orderPhysicalCardBtn');
    if (!root) return;
    root.replaceChildren();
    const activeOrder = cardOrders.find(order => activeCardOrderStatuses.includes(order.status));
    if (button) {
      button.disabled = !currentUser || Boolean(activeOrder);
      button.textContent = activeOrder ? 'Demande déjà envoyée' : 'Commander ma carte physique';
    }
    if (!cardOrders.length) {
      const note = document.createElement('p');
      note.className = 'form-note';
      note.textContent = currentUser ? 'Aucune demande de carte pour le moment.' : 'Connectez-vous pour commander votre carte.';
      root.append(note);
      return;
    }
    cardOrders.forEach(order => {
      const item = document.createElement('div');
      item.className = 'card-order-item';
      const details = document.createElement('div');
      const title = document.createElement('strong');
      title.textContent = 'Carte physique TESTE';
      const date = document.createElement('small');
      date.textContent = new Date(order.created_at).toLocaleDateString('fr-FR');
      details.append(title,date);
      const status = document.createElement('span');
      status.className = 'card-order-status';
      status.textContent = cardOrderLabels[order.status] || order.status;
      item.append(details,status);
      root.append(item);
    });
  }

  async function loadCardOrderAdminRequests() {
    const root = $('cardOrderAdminList');
    const panel = $('cardOrderAdminPanel');
    if (panel) panel.hidden = !isTesteAdmin();
    if (!isTesteAdmin() || !root) return;
    const { data, error } = await client.from('teste_card_orders')
      .select('id,user_id,full_name,account_id,status,created_at')
      .order('created_at', { ascending: false })
      .limit(100);
    if (error) {
      root.textContent = 'Impossible de charger les commandes. Vérifiez la migration Supabase.';
      console.error('TESTE admin card orders:', error);
      return;
    }
    root.replaceChildren();
    (data || []).forEach(order => {
      const row = document.createElement('article');
      row.className = 'mobile-request';
      const top = document.createElement('div');
      top.className = 'mobile-request-top';
      const name = document.createElement('strong');
      name.textContent = order.full_name || 'Client TESTE';
      const status = document.createElement('span');
      status.className = 'card-order-status';
      status.textContent = cardOrderLabels[order.status] || order.status;
      top.append(name, status);
      const meta = document.createElement('div');
      meta.className = 'mobile-request-meta';
      meta.textContent = 'Compte ' + formatAccount(order.account_id) + ' · ' +
        new Date(order.created_at).toLocaleString('fr-FR') + ' · Réf. ' + order.id.slice(0,8).toUpperCase();
      row.append(top, meta);
      root.append(row);
    });
    if (!root.childElementCount) root.textContent = 'Aucune commande reçue pour le moment.';
  }

  async function loadPhysicalCardOrders() {
    if (!client || !currentUser) return;
    const { data, error } = await client.from('teste_card_orders')
      .select('id,status,created_at')
      .eq('user_id', currentUser.id)
      .order('created_at', { ascending: false })
      .limit(10);
    if (error) throw error;
    cardOrders = data || [];
    renderCardOrders();
  }

  async function createPhysicalCardOrder() {
    const button = $('orderPhysicalCardBtn');
    if (!currentUser || !profile) {
      toastMessage('Connectez-vous pour demander votre carte physique.');
      return;
    }
    if (cardOrders.some(order => activeCardOrderStatuses.includes(order.status))) {
      toastMessage('Une demande de carte est déjà en cours.');
      renderCardOrders();
      return;
    }
    if (button) button.disabled = true;
    try {
      const { data, error } = await client.from('teste_card_orders').insert({
        user_id: currentUser.id,
        full_name: profile.full_name || currentUser.user_metadata?.full_name || 'Utilisateur TESTE',
        account_id: profile.account_id,
        status: 'pending'
      }).select('id,status,created_at').single();
      if (error) throw error;
      cardOrders.unshift(data);
      renderCardOrders();
      toastMessage('Votre demande de carte physique a été envoyée.');
    } catch (error) {
      console.error('TESTE physical card order:', error);
      toastMessage(error.message || 'Impossible d’envoyer votre demande. Vérifiez que le service est activé.');
      if (button) button.disabled = false;
    }
  }

  let mobileRequests = [];
  const mobileOperatorNames = { mpesa:'M-Pesa', airtel:'Airtel Money', orange:'Orange Money', afrimoney:'Afrimoney' };
  const mobileStatusLabels = { pending:'Demande reçue', processing:'En traitement', completed:'Transfert confirmé', rejected:'Refusée · montant restitué', cancelled:'Annulée · montant restitué' };
  const isTesteAdmin = () => currentUser?.app_metadata?.role === 'super_admin';

  function renderMobileRequests() {
    const root = $('mobileRequestList');
    if (!root) return;
    root.replaceChildren();
    if (!mobileRequests.length) {
      const empty = document.createElement('p');
      empty.className = 'form-note';
      empty.textContent = 'Aucune demande de retrait pour le moment.';
      root.append(empty);
      return;
    }
    mobileRequests.forEach(item => {
      const row = document.createElement('article');
      row.className = 'mobile-request';
      const top = document.createElement('div');
      top.className = 'mobile-request-top';
      const title = document.createElement('strong');
      title.textContent = mobileOperatorNames[item.operator] || item.operator;
      const status = document.createElement('span');
      status.className = 'mobile-status ' + item.status;
      status.textContent = mobileStatusLabels[item.status] || item.status;
      top.append(title,status);
      const meta = document.createElement('div');
      meta.className = 'mobile-request-meta';
      const amount = money(item.amount_minor,item.currency);
      meta.textContent = amount + ' · ' + item.phone_number + ' · ' + new Date(item.created_at).toLocaleString('fr-FR');
      row.append(top,meta);
      if (item.external_reference) {
        const ref = document.createElement('div');
        ref.className = 'mobile-request-meta';
        ref.textContent = 'Référence : ' + item.external_reference;
        row.append(ref);
      }
      if (item.status === 'pending') {
        const actions = document.createElement('div');
        actions.className = 'mobile-request-actions';
        const cancel = document.createElement('button');
        cancel.type = 'button';
        cancel.textContent = 'Annuler la demande';
        cancel.addEventListener('click',() => cancelMobileRequest(item.id));
        actions.append(cancel);
        row.append(actions);
      }
      root.append(row);
    });
  }

  async function loadMobileRequests() {
    if (!client || !currentUser) return;
    const { data, error } = await client.from('teste_mobile_requests')
      .select('id,operator,phone_number,currency,amount_minor,status,external_reference,created_at')
      .eq('user_id',currentUser.id).order('created_at',{ascending:false}).limit(40);
    if (error) throw error;
    mobileRequests = data || [];
    renderMobileRequests();
    const adminPanel = $('mobileAdminPanel');
    if (adminPanel) adminPanel.hidden = !isTesteAdmin();
    if (isTesteAdmin()) await loadMobileAdminRequests();
  }

  async function createMobileRequest() {
    const button = $('mobileRequestBtn');
    const operator = $('mobileOperator')?.value;
    const phone = String($('mobilePhone')?.value || '').trim();
    const amount = Number($('mobileAmount')?.value || 0);
    const currency = $('mobileCurrency')?.value || 'USD';
    const normalizedPhone = phone.replace(/[\s().-]/g,'');
    if (!currentUser) { toastMessage('Connectez-vous pour continuer.'); return; }
    if (!Object.hasOwn(mobileOperatorNames,operator)) { toastMessage('Choisissez un opérateur valide.'); return; }
    if (!/^\+?[0-9]{9,15}$/.test(normalizedPhone)) { toastMessage('Vérifiez le numéro du portefeuille mobile.'); $('mobilePhone')?.focus(); return; }
    if (!Number.isFinite(amount) || amount <= 0 || amount > 1000000) { toastMessage('Saisissez un montant valide.'); $('mobileAmount')?.focus(); return; }
    if (currency === 'USD' && Math.round(amount*100) <= 0) { toastMessage('Montant invalide.'); return; }
    if (button) button.disabled = true;
    try {
      const { data, error } = await client.rpc('teste_mobile_request_create',{
        p_operator:operator,p_phone_number:normalizedPhone,p_amount:amount,p_currency:currency,
        p_idempotency_key:(pendingMobileIdempotencyKey || (pendingMobileIdempotencyKey = makeIdempotencyKey()))
      });
      if (error) throw error;
      pendingMobileIdempotencyKey = null;
      $('mobileAmount').value = '';
      $('mobilePhone').value = '';
      await loadWallet();
      await loadMobileRequests();
      toastMessage('Demande de retrait reçue. Montant de démonstration réservé : ' + money(data.amount_minor,currency) + '.');
    } catch (error) {
      toastMessage(error.message || 'Impossible d’enregistrer la demande.');
    } finally { if (button) button.disabled = false; }
  }

  async function cancelMobileRequest(id) {
    try {
      const { error } = await client.rpc('teste_mobile_request_cancel',{p_request_id:id});
      if (error) throw error;
      await loadWallet();
      await loadMobileRequests();
      toastMessage('Demande de retrait annulée. Le montant de démonstration a été restitué.');
    } catch (error) { toastMessage(error.message || 'Annulation impossible.'); }
  }

  async function loadMobileAdminRequests() {
    if (!isTesteAdmin()) return;
    const root = $('mobileAdminList');
    if (!root) return;
    const { data, error } = await client.rpc('teste_mobile_admin_list');
    if (error) { root.textContent = 'Impossible de charger les demandes administratives.'; return; }
    root.replaceChildren();
    (data || []).forEach(item => {
      const row = document.createElement('article');
      row.className = 'mobile-request';
      const title = document.createElement('strong');
      title.textContent = (mobileOperatorNames[item.operator] || item.operator) + ' · ' + money(item.amount_minor,item.currency);
      const meta = document.createElement('div');
      meta.className = 'mobile-request-meta';
      meta.textContent = item.phone_number + ' · ' + (item.full_name || 'Client TESTE') + ' · ' + (mobileStatusLabels[item.status] || item.status);
      row.append(title,meta);
      const actions = document.createElement('div');
      actions.className = 'mobile-request-actions';
      if (item.status === 'pending') {
        const process = document.createElement('button');
        process.className = 'primary'; process.type = 'button'; process.textContent = 'Prendre en charge';
        process.addEventListener('click',() => updateMobileRequest(item.id,'processing',''));
        actions.append(process);
      }
      if (item.status === 'processing') {
        const complete = document.createElement('button');
        complete.className = 'primary'; complete.type = 'button'; complete.textContent = 'Confirmer le transfert';
        complete.addEventListener('click',() => {
          const ref = window.prompt('Référence de la transaction opérateur :');
          if (ref && ref.trim()) updateMobileRequest(item.id,'completed',ref.trim());
        });
        actions.append(complete);
      }
      if (['pending','processing'].includes(item.status)) {
        const reject = document.createElement('button');
        reject.type = 'button'; reject.textContent = 'Refuser et restituer';
        reject.addEventListener('click',() => updateMobileRequest(item.id,'rejected',''));
        actions.append(reject);
      }
      if (actions.childElementCount) row.append(actions);
      root.append(row);
    });
    if (!root.childElementCount) root.textContent = 'Aucune demande à traiter.';
  }

  async function updateMobileRequest(id,status,reference) {
    try {
      const { error } = await client.rpc('teste_mobile_admin_update',{
        p_request_id:id,p_status:status,p_external_reference:reference || null
      });
      if (error) throw error;
      await loadWallet();
      await loadMobileRequests();
      toastMessage(status === 'completed' ? 'Retrait confirmé dans la démonstration.' : status === 'rejected' ? 'Demande refusée et montant restitué.' : 'Demande de retrait prise en charge.');
    } catch (error) { toastMessage(error.message || 'Mise à jour impossible.'); }
  }

  async function lookupRecipient() {
    const input = $('sendRecipientAccount');
    const hint = $('sendRecipientName');
    if (!input || !client) return null;
    const account = normalizeAccount(input.value);
    recipientMatch = null;
    if (hint) hint.textContent = '';
    if (!/^[0-9]{8}$/.test(account)) {
      if (account) {
        if (hint) hint.textContent = 'Le numéro doit contenir 8 chiffres.';
      }
      return null;
    }
    const { data, error } = await client.rpc('teste_lookup_account', { p_account_number: account });
    if (error) {
      if (hint) hint.textContent = error.message || 'Compte TESTE introuvable.';
      return null;
    }
    recipientMatch = data;
    if (hint) {
      const { data: certified, error: badgeError } = await client.rpc('teste_is_account_certified', { p_account_id: data.account_id });
      hint.replaceChildren(document.createTextNode(data.full_name + ' · ' + formatAccount(data.account_id)));
      if (!badgeError && certified === true) hint.append(createVerifiedBadge());
    }
    return data;
  }

  async function handleSend(event) {
    event.preventDefault();
    event.stopImmediatePropagation();
    const button = $('sendTransferBtn');
    const account = normalizeAccount($('sendRecipientAccount')?.value);
    const amount = Number($('sendAmount')?.value || 0);
    const from = $('sendFrom')?.value || 'USD';
    const to = $('sendTo')?.value || 'CDF';
    if (!currentUser) {
      toastMessage('Connectez-vous pour envoyer de l’argent.');
      return;
    }
    if (!/^[0-9]{8}$/.test(account)) {
      toastMessage('Saisissez le numéro de compte TESTE à 8 chiffres.');
      $('sendRecipientAccount')?.focus();
      return;
    }
    if (!Number.isFinite(amount) || amount <= 0) {
      toastMessage('Saisissez un montant supérieur à zéro.');
      $('sendAmount')?.focus();
      return;
    }
    if (!recipientMatch || recipientMatch.account_id !== account) {
      const match = await lookupRecipient();
      if (!match) {
        toastMessage('Vérifiez le numéro de compte du bénéficiaire.');
        return;
      }
    }
    if (!pendingIdempotencyKey) pendingIdempotencyKey = makeIdempotencyKey();
    if (button) button.disabled = true;
    try {
      const { data, error } = await client.rpc('teste_demo_send', {
        p_recipient_account: account,
        p_amount: amount,
        p_sender_currency: from,
        p_recipient_currency: to,
        p_idempotency_key: pendingIdempotencyKey
      });
      if (error) throw error;
      pendingIdempotencyKey = null;
      if ($('sendAmount')) $('sendAmount').value = '';
      updateSendConversion();
      if ($('sendRecipientAccount')) $('sendRecipientAccount').value = '';
      if ($('sendRecipientName')) $('sendRecipientName').textContent = '';
      recipientMatch = null;
      await loadWallet();
      toastMessage('Envoi effectué à ' + (data?.recipient_name || 'votre bénéficiaire') + '.');
    } catch (error) {
      toastMessage(error.message || 'Le transfert n’a pas pu être effectué.');
    } finally {
      if (button) button.disabled = false;
    }
  }

  async function startScanner() {
    const reader = $('accountQrReader');
    if (!reader) return;
    if (!window.Html5Qrcode) {
      toastMessage('Le scanner n’est pas disponible. Saisissez le numéro manuellement.');
      return;
    }
    reader.hidden = false;
    reader.replaceChildren();
    try {
      scanner = new Html5Qrcode('accountQrReader');
      const cameras = await Html5Qrcode.getCameras();
      if (!cameras.length) throw new Error('Aucune caméra disponible.');
      const camera = cameras.find(c => /back|rear|environment|arrière/i.test(c.label)) || cameras[0];
      await scanner.start(
        camera.id,
        { fps: 10, qrbox: { width: 230, height: 230 }, aspectRatio: 1 },
        async decodedText => {
          const match = String(decodedText).trim().match(/^(?:TESTE:)?\s*([0-9]{8})$/i);
          if (!match) {
            toastMessage('Ce QR code ne contient pas un numéro de compte TESTE.');
            return;
          }
          const input = $('sendRecipientAccount');
          if (input) input.value = match[1];
          await stopScanner();
          await lookupRecipient();
          document.querySelector('#sendRecipientAccount')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
        },
        () => {}
      );
    } catch (error) {
      await stopScanner();
      toastMessage(error.message || 'Impossible d’ouvrir la caméra. Vérifiez son autorisation.');
    }
  }

  async function stopScanner() {
    if (scanner) {
      try {
        if (scanner.isScanning) await scanner.stop();
        await scanner.clear();
      } catch (error) {}
      scanner = null;
    }
    const reader = $('accountQrReader');
    if (reader) {
      reader.hidden = true;
      reader.replaceChildren();
    }
  }

  function clearWallet() {
    currentUser = null;
    profile = null;
    balances = { USD: 0, CDF: 0 };
    transfers = [];
    recipientMatch = null;
    pendingIdempotencyKey = null;
    pendingMobileIdempotencyKey = null;
    renderBalances();
    renderHistory();
    setText('profileAccountLine', 'Espace personnel');
    setText('cardAccountNumber', '—');
    setText('cardOwner', 'Titulaire TESTE');
    const receive = $('receive')?.querySelector('.receive-code strong');
    if (receive) receive.textContent = 'Connectez-vous';
    $('receiveQr')?.replaceChildren();
    $('cardQr')?.replaceChildren();
    mobileRequests = [];
    cardOrders = [];
    setText('rewardBalance','—'); setText('referralStats','Connectez-vous pour afficher vos parrainages.');
    if ($('rewardAdminPanel')) $('rewardAdminPanel').hidden = true;
    renderCardOrders();
    renderMobileRequests();
    if ($('mobileAdminPanel')) $('mobileAdminPanel').hidden = true;
  }

  async function loadRewards() {
    if (!currentUser || !client) return;
    const referralCode = currentUser.user_metadata?.referral_code;
    if (referralCode) {
      const { error: referralError } = await client.rpc('teste_register_referral', { p_referral_code: referralCode });
      if (referralError && !/déjà|already|self/i.test(referralError.message || '')) console.warn('TESTE referral:', referralError);
    }
    const [{ data: rewards, error: rewardError }, { data: referrals, error: referralListError }, { data: identity, error: identityError }] = await Promise.all([
      client.from('teste_reward_ledger').select('id,amount_units,reason,status,created_at,reference').eq('user_id', currentUser.id).order('created_at', { ascending: false }).limit(50),
      client.from('teste_referrals').select('id,status,created_at').eq('referrer_id', currentUser.id).order('created_at', { ascending: false }).limit(100),
      client.from('teste_identity_requests').select('id,document_type,status,created_at,reviewed_at').eq('user_id', currentUser.id).order('created_at', { ascending: false }).limit(1)
    ]);
    if (rewardError) throw rewardError;
    if (referralListError) throw referralListError;
    if (identityError) throw identityError;
    const total = (rewards || []).filter(x => x.status === 'credited').reduce((sum, x) => sum + Number(x.amount_units || 0), 0);
    setText('rewardBalance', '$ ' + (total / 100).toFixed(2) + ' de bonus TESTE');
    setText('referralStats', (referrals || []).filter(x => x.status === 'qualified').length + ' parrainage(s) confirmé(s).');
    const link = profile?.account_id ? new URL(window.location.href) : null;
    if (link) { link.search = ''; link.searchParams.set('ref', profile.account_id); setText('referralLink', link.href); }
    const last = identity?.[0];
    setText('identityStatus', last ? 'Statut : ' + ({pending:'en attente de vérification',approved:'certifié',rejected:'refusé'}[last.status] || last.status) + (last.status === 'approved' ? ' · Bonus promotionnel de 2 USD accordé.' : '') : 'Statut : non certifié.');
    const history = $('rewardHistory');
    if (history) {
      history.replaceChildren();
      if (!(rewards || []).length) history.textContent = 'Aucune récompense pour le moment.';
      (rewards || []).forEach(item => {
        const row = document.createElement('div'); row.className = 'activity-row';
        const label = document.createElement('span'); label.textContent = ({referral:'Parrainage',referral_welcome:'Bonus de bienvenue parrainage',promo:'Code promotionnel',identity:'Certification du compte'}[item.reason] || item.reason) + ' · ' + item.status;
        const amount = document.createElement('strong'); amount.textContent = '+ $ ' + (Number(item.amount_units)/100).toFixed(2);
        row.append(label, amount); history.append(row);
      });
    }
    const admin = isTesteAdmin();
    if ($('rewardAdminPanel')) $('rewardAdminPanel').hidden = !admin;
    if (admin) await loadIdentityAdminRequests();
  }

  async function loadIdentityAdminRequests() {
    if (!isTesteAdmin()) return;
    const root = $('identityAdminList'); if (!root) return;
    const { data, error } = await client.from('teste_identity_requests').select('id,user_id,document_type,status,created_at,photo_path').eq('status','pending').order('created_at',{ascending:true}).limit(100);
    if (error) { root.textContent = 'Impossible de charger les demandes : ' + error.message; return; }
    const requests = data || [];
    const userIds = [...new Set(requests.map(item => item.user_id).filter(Boolean))];
    let profileByUser = new Map();
    if (userIds.length) {
      const { data: profiles, error: profilesError } = await client.from('teste_profiles')
        .select('user_id,full_name,account_id')
        .in('user_id', userIds);
      if (profilesError) {
        root.textContent = 'Impossible de charger les noms et numéros des comptes : ' + profilesError.message;
        return;
      }
      profileByUser = new Map((profiles || []).map(profile => [profile.user_id, profile]));
    }
    root.replaceChildren();
    requests.forEach(item => {
      const profile = profileByUser.get(item.user_id);
      const accountName = profile?.full_name || 'Nom du titulaire indisponible';
      const accountNumber = profile?.account_id ? formatAccount(profile.account_id) : 'Numéro TESTE indisponible';
      const row = document.createElement('article'); row.className='mobile-request';
      const meta = document.createElement('div'); meta.className='mobile-request-meta';
      meta.textContent = 'Compte TESTE : ' + accountName + ' · N° ' + accountNumber + ' · ' +
        ({national_id:'Carte d’identité',voter_card:'Carte d’électeur',passport:'Passeport',driving_license:'Permis de conduire',other:'Autre document'}[item.document_type] || item.document_type) + ' · ' + new Date(item.created_at).toLocaleString('fr-FR');
      const actions = document.createElement('div'); actions.className='mobile-request-actions';
      if (item.photo_path) {
        const photoBtn = document.createElement('button');
        photoBtn.type = 'button';
        photoBtn.textContent = 'Consulter la pièce jointe';
        photoBtn.addEventListener('click', async () => {
          photoBtn.disabled = true;
          try {
            const { data, error } = await client.storage.from('teste-identity-documents').download(item.photo_path);
            if (error) throw error;
            const objectUrl = URL.createObjectURL(data);
            const opened = window.open(objectUrl, '_blank', 'noopener');
            if (!opened) toastMessage('Autorisez l’ouverture d’un nouvel onglet pour consulter le document.');
            window.setTimeout(() => URL.revokeObjectURL(objectUrl), 60000);
          } catch (error) {
            toastMessage(error.message || 'Impossible de consulter la pièce jointe.');
          } finally { photoBtn.disabled = false; }
        });
        actions.append(photoBtn);
      } else {
        const noPhoto = document.createElement('small');
        noPhoto.textContent = 'Aucune photo jointe';
        actions.append(noPhoto);
      }
      for (const [status,label] of [['approved','Approuver après vérification'],['rejected','Refuser']]) {
        const btn=document.createElement('button'); btn.type='button'; btn.textContent=label;
        btn.addEventListener('click',async()=>{btn.disabled=true;const {error:reviewError}=await client.rpc('teste_admin_review_identity',{p_request_id:item.id,p_decision:status});if(reviewError){toastMessage(reviewError.message);btn.disabled=false;return;}toastMessage(status === 'approved' ? 'Compte certifié et bonus de 2 USD crédité.' : 'Demande refusée.');await loadRewards();await loadWallet();});
        actions.append(btn);
      }
      row.append(meta,actions);root.append(row);
    });
    if (!root.childElementCount) root.textContent='Aucune demande en attente.';
  }

  function bindRewardEvents() {
    $('copyReferralLink')?.addEventListener('click', async()=>{const value=$('referralLink')?.value||'';if(!value||value.startsWith('Connectez')){toastMessage('Connectez-vous d’abord.');return;}try{await navigator.clipboard.writeText(value);toastMessage('Lien de parrainage copié.');}catch(e){toastMessage('Copiez le lien affiché.');}});
    $('shareReferralLink')?.addEventListener('click', async()=>{const value=$('referralLink')?.value||'';if(!value||value.startsWith('Connectez')){toastMessage('Connectez-vous d’abord.');return;}const shareData={title:'Rejoignez TESTE',text:'Découvrez TESTE avec mon lien personnel :',url:value};try{if(navigator.share)await navigator.share(shareData);else{await navigator.clipboard.writeText(value);toastMessage('Lien copié pour le partager.');}}catch(e){if(e.name!=='AbortError')toastMessage('Partage indisponible sur cet appareil.');}});
    $('redeemPromoBtn')?.addEventListener('click',async()=>{if(!currentUser){toastMessage('Connectez-vous.');return;}const code=String($('promoCodeInput')?.value||'').trim().toUpperCase();const message=$('promoMessage');if(!code){message.textContent='Saisissez un code.';return;}const {data,error}=await client.rpc('teste_redeem_promo',{p_code:code});message.textContent=error?error.message:'Code accepté : bonus promotionnel ajouté.';if(!error){$('promoCodeInput').value='';await loadRewards();}});
    $('identityRequestBtn')?.addEventListener('click',async()=>{
      if(!currentUser){toastMessage('Connectez-vous.');return;}
      const documentType=$('identityDocumentType')?.value;
      const button=$('identityRequestBtn');
      button.disabled=true;
      try {
        const {error}=await client.rpc('teste_submit_identity_request',{p_document_type:documentType});
        if(error) throw error;
        setText('identityStatus','Demande envoyée. Aucun document ni aucune photo ne sont demandés dans l’application. Attendez les instructions officielles de l’équipe TESTE.');
        await loadRewards();
      } catch(error) {
        setText('identityStatus',error.message||'Impossible d’envoyer la demande.');
      } finally {button.disabled=false;}
    });
    $('createPromoBtn')?.addEventListener('click',async()=>{if(!isTesteAdmin())return;const code=String($('adminPromoCode')?.value||'').trim().toUpperCase();const limit=Number($('adminPromoLimit')?.value||0);const {error}=await client.rpc('teste_admin_create_promo',{p_code:code,p_max_redemptions:limit});setText('adminPromoMessage',error?error.message:'Code promotionnel créé. Bonus par utilisation : 1 USD promotionnel.');if(!error)$('adminPromoCode').value='';});
  }

  function bindEvents() {
    bindRewardEvents();
    $('sendTransferBtn')?.addEventListener('click', handleSend, true);
    $('mobileRequestBtn')?.addEventListener('click', createMobileRequest);
    $('refreshMobileRequests')?.addEventListener('click', () => loadMobileRequests().catch(error => toastMessage(error.message || 'Actualisation impossible.')));
    $('copyReceiveId')?.addEventListener('click', async event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      if (!profile?.account_id) {
        toastMessage('Connectez-vous pour afficher votre numéro.');
        return;
      }
      try {
        await navigator.clipboard.writeText(profile.account_id);
        toastMessage('Numéro de compte copié.');
      } catch (error) {
        toastMessage('Votre numéro : ' + formatAccount(profile.account_id));
      }
    }, true);
    $('toggleBalance')?.addEventListener('click', event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      hiddenBalance = !hiddenBalance;
      renderBalances();
      $('toggleBalance')?.setAttribute('aria-label', hiddenBalance ? 'Afficher le solde' : 'Masquer le solde');
    }, true);
    $('sendRecipientAccount')?.addEventListener('blur', lookupRecipient);
    $('sendRecipientAccount')?.addEventListener('input', () => {
      recipientMatch = null;
      setText('sendRecipientName', '');
    });
    ['sendAmount', 'sendFrom', 'sendTo'].forEach(id => {
      $(id)?.addEventListener('input', updateSendConversion);
      $(id)?.addEventListener('change', updateSendConversion);
    });
    $('startAccountScan')?.addEventListener('click', startScanner);
    $('stopAccountScan')?.addEventListener('click', stopScanner);
    $('orderPhysicalCardBtn')?.addEventListener('click', createPhysicalCardOrder);
    $('refreshCardOrderAdmin')?.addEventListener('click', () => loadCardOrderAdminRequests().then(() => toastMessage('Liste des commandes actualisée.')).catch(error => toastMessage(error.message || 'Actualisation impossible.')));
    document.addEventListener('click', event => {
      const go = event.target instanceof Element ? event.target.closest('[data-go]') : null;
      if (go && go.dataset.go !== 'send') stopScanner();
    });
  }

  async function initialize() {
    if (!window.TESTE_SUPABASE_CLIENT) return;
    client = window.TESTE_SUPABASE_CLIENT;
    bindEvents();
    client.auth.onAuthStateChange((event, session) => {
      if (session?.user) {
        currentUser = session.user;
        loadCardOrderAdminRequests().catch(error => console.error('TESTE admin card orders:', error));
        window.setTimeout(() => loadWallet().catch(error => {
          console.error('TESTE wallet load:', error);
          toastMessage('Impossible de charger vos comptes : ' + (error.message || 'réessayez.'));
        }), 0);
      } else if (event === 'SIGNED_OUT') {
        clearWallet();
      }
    });
    const { data, error } = await client.auth.getSession();
    if (error) {
      console.error('TESTE session:', error);
      return;
    }
    if (data.session?.user) {
      currentUser = data.session.user;
      // Afficher et charger les commandes admin même si le chargement du portefeuille échoue.
      await loadCardOrderAdminRequests().catch(error => console.error('TESTE admin card orders:', error));
      try {
        await loadWallet();
      } catch (loadError) {
        console.error('TESTE wallet load:', loadError);
        toastMessage('Comptes indisponibles : ' + (loadError.message || 'exécutez la migration SQL.'));
      }
    } else {
      clearWallet();
    }
    if (client.channel) {
      channel = client.channel('teste-wallet-live')
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_wallets' }, () => {
          if (currentUser) loadWallet().catch(() => {});
        })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_transfers' }, () => {
          if (currentUser) loadWallet().catch(() => {});
        })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_mobile_requests' }, () => {
          if (currentUser) loadMobileRequests().catch(() => {});
        })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_cards' }, () => {
          if (currentUser) loadWallet().catch(() => {});
        })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_reward_ledger' }, () => { if (currentUser) loadRewards().catch(() => {}); })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'teste_identity_requests' }, () => { if (currentUser) loadRewards().catch(() => {}); })
        .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'teste_card_orders' }, payload => {
          if (!currentUser) return;
          if (isTesteAdmin()) toastMessage('Nouvelle commande de carte physique reçue.');
          loadCardOrderAdminRequests().catch(() => {});
          if (payload.new?.user_id === currentUser.id) loadPhysicalCardOrders().catch(() => {});
        })
        .subscribe();
    }
  }

  window.TESTE_WALLET_REFRESH = () => loadWallet();
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initialize, { once: true });
  } else {
    initialize();
  }
})();
