// The UI and /invoke API share the same CloudFront distribution in production.
// EDGAR_API_URL remains an escape hatch for local development or a separate API.
const endpoint = (window.EDGAR_API_URL || window.location.origin).replace(/\/$/, '');
const form = document.querySelector('#research-form');
const promptInput = document.querySelector('#prompt');
const emptyState = document.querySelector('#empty-state');
const researchView = document.querySelector('#research-view');
const questionHeading = document.querySelector('#question-heading');
const answerBody = document.querySelector('#answer-body');
const answerLabel = document.querySelector('#answer-label');
const streamingLabel = document.querySelector('#streaming-label');
const statusMarker = document.querySelector('#status-marker');
const trail = document.querySelector('#trail');
const sessionDisplay = document.querySelector('#answer-session');
const recentSessions = document.querySelector('#recent-sessions');
let sessionId = sessionStorage.getItem('edgar-session') || `desk-${crypto.randomUUID().slice(0, 12)}`;
let currentPrompt = '';
let retryTimer;

function sha256Hex(text) {
  return crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)).then(buffer =>
    [...new Uint8Array(buffer)].map(byte => byte.toString(16).padStart(2, '0')).join(''));
}

function updateTrail(label, detail, state = 'active') {
  const item = document.createElement('div');
  item.className = `trail-item ${state}`;
  item.innerHTML = `<span class="trail-dot"></span><div><strong>${label}</strong><small>${detail}</small></div>`;
  trail.append(item);
  return item;
}

function resetTrail() { trail.innerHTML = ''; updateTrail('Request received', 'Preparing research stream'); }

function setResearchView(prompt) {
  currentPrompt = prompt;
  emptyState.classList.add('hidden');
  researchView.classList.remove('hidden');
  questionHeading.textContent = prompt;
  answerBody.innerHTML = '<span class="cursor"></span>';
  answerLabel.textContent = 'Answer';
  streamingLabel.textContent = 'STREAMING';
  statusMarker.style.background = 'var(--cyan)';
  sessionDisplay.textContent = `SESSION ${sessionId}`;
  resetTrail();
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

function addRecent(prompt) {
  const button = document.createElement('button');
  button.className = 'recent-session'; button.type = 'button'; button.textContent = prompt;
  button.title = prompt; button.addEventListener('click', () => startResearch(prompt));
  recentSessions.prepend(button);
  while (recentSessions.children.length > 5) recentSessions.lastElementChild.remove();
}

function appendAnswer(text) {
  const cursor = answerBody.querySelector('.cursor');
  if (cursor) cursor.remove();
  answerBody.append(document.createTextNode(text));
  const newCursor = document.createElement('span'); newCursor.className = 'cursor'; answerBody.append(newCursor);
}

function isIndexingNotice(text) { return /being indexed|archived and is being indexed|ask again shortly/i.test(text); }

async function streamRequest(prompt) {
  const body = JSON.stringify({ prompt, sessionId: sessionId });
  const hash = await sha256Hex(body);
  const response = await fetch(`${endpoint}/invoke`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-amz-content-sha256': hash }, body });
  if (!response.ok) throw new Error(`Research request failed (${response.status})`);
  if (!response.body) throw new Error('The response stream was not available');
  const reader = response.body.getReader(); const decoder = new TextDecoder(); let text = ''; let indexing = false; let jobId = null; let buffer = '';
  while (true) {
    const { value, done } = await reader.read(); if (done) break;
    const chunk = decoder.decode(value, { stream: true });
    buffer += chunk;
    const frames = buffer.split('\n\n'); buffer = frames.pop() || '';
    for (const frame of frames) {
      const data = frame.split('\n').find(line => line.startsWith('data:'))?.slice(5).trim();
      if (!data) continue;
      try {
        const event = JSON.parse(data);
        if (event.text) { text += event.text; appendAnswer(event.text); }
        if (event.jobId) jobId = event.jobId;
        if (event.status === 'INDEXING' || isIndexingNotice(event.text || '')) indexing = true;
        if (event.error) { text += event.error; appendAnswer(`\n\n${event.error}`); }
      } catch { text += data; appendAnswer(data); }
    }
  }
  if (buffer.trim()) { try { const event = JSON.parse(buffer.replace(/^data:\s*/, '')); if (event.text) { text += event.text; appendAnswer(event.text); } } catch { /* incomplete trailing frame */ } }
  const cursor = answerBody.querySelector('.cursor'); if (cursor) cursor.remove();
  return { text, indexing, jobId };
}

async function waitForIndexing(jobId, prompt) {
  updateTrail('Filing archived', 'Waiting for knowledge base indexing', 'done');
  updateTrail('Indexing SEC evidence', 'The answer will continue automatically');
  while (true) {
    await new Promise(resolve => setTimeout(resolve, 7000));
    const response = await fetch(`${endpoint}/jobs/${encodeURIComponent(jobId)}`, { headers: { Accept: 'application/json' } });
    if (!response.ok) throw new Error(`Unable to read indexing status (${response.status})`);
    const job = await response.json();
    if (job.status === 'COMPLETE') return startResearch(prompt, { retry: true });
    if (job.status === 'FAILED') throw new Error(job.error || 'Filing indexing failed');
    const last = trail.lastElementChild?.querySelector('small');
    if (last) last.textContent = job.status === 'ARCHIVING' ? 'Preparing filing archive' : 'Bedrock is indexing the filing';
  }
}

async function startResearch(prompt, { retry = false } = {}) {
  clearTimeout(retryTimer); prompt = prompt.trim(); if (!prompt) return;
  setResearchView(prompt); if (!retry) addRecent(prompt); form.querySelector('button').disabled = true;
  try {
    updateTrail('Searching SEC evidence', 'Querying verified filing excerpts');
    const result = await streamRequest(prompt);
    if (result.indexing) {
      answerLabel.textContent = 'Filing ingestion in progress'; streamingLabel.textContent = 'INDEXING'; statusMarker.style.background = 'var(--orange)';
      if (result.jobId) await waitForIndexing(result.jobId, prompt);
      else throw new Error('The filing job did not return a tracking ID');
    } else { streamingLabel.textContent = 'COMPLETE'; statusMarker.style.background = 'var(--lime)'; updateTrail('Answer grounded', 'Verified filing evidence returned', 'done'); }
  } catch (error) { answerLabel.textContent = 'Research unavailable'; streamingLabel.textContent = 'ERROR'; statusMarker.style.background = '#ff7c84'; appendAnswer(`\n\n${error.message}. Check the API endpoint and try again.`); updateTrail('Request failed', error.message); }
  finally { form.querySelector('button').disabled = false; }
}

form.addEventListener('submit', event => { event.preventDefault(); startResearch(promptInput.value); });
document.querySelectorAll('[data-prompt]').forEach(button => button.addEventListener('click', () => { promptInput.value = button.dataset.prompt; promptInput.focus(); }));
document.querySelector('#new-research').addEventListener('click', () => { researchView.classList.add('hidden'); emptyState.classList.remove('hidden'); promptInput.focus(); });
document.querySelector('#new-research-secondary').addEventListener('click', () => { researchView.classList.add('hidden'); emptyState.classList.remove('hidden'); promptInput.focus(); });
document.querySelector('#copy-answer').addEventListener('click', async event => { await navigator.clipboard.writeText(answerBody.innerText); event.currentTarget.textContent = 'Copied'; setTimeout(() => event.currentTarget.textContent = 'Copy answer', 1400); });
promptInput.addEventListener('keydown', event => { if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') form.requestSubmit(); });
sessionStorage.setItem('edgar-session', sessionId);
