# EDGAR Research Desk frontend

This is a dependency-free static frontend for the CloudFront streaming endpoint.
When served by the Terraform-managed distribution it automatically uses the
same-origin `/invoke` API. Set `window.EDGAR_API_URL` before loading `app.js`
only when the API endpoint differs (for example, during local development):

```html
<script>window.EDGAR_API_URL = "https://your-cloudfront-domain";</script>
<script src="app.js" type="module"></script>
```

The browser computes the SHA-256 request-body hash required by CloudFront OAC,
keeps a client session ID, renders the response as it streams, and retries a
question automatically when the backend says a new filing is being indexed.

For local preview:

```bash
python3 -m http.server 4173 --directory frontend
```

The orchestrator image must be rebuilt and published after the CORS middleware
change so browser requests can send `x-amz-content-sha256`.
