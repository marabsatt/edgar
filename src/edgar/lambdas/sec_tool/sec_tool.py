import re
from functools import lru_cache
from html import escape
from urllib.parse import urlparse

import requests
from bs4 import BeautifulSoup
from playwright.sync_api import sync_playwright


SEC_USER_AGENT = "SecResearchAssistant mitchelrabsatt@gmail.com"
SEC_HEADERS = {"User-Agent": SEC_USER_AGENT}
SEC_TICKERS_URL = "https://www.sec.gov/files/company_tickers.json"
SEC_SUBMISSIONS_URL = "https://data.sec.gov/submissions/CIK{cik:010d}.json"


SECTION_PATTERNS = {
    "Item 1": r"Item\s+1\.?\s+Business",
    "Item 1A": r"Item\s+1A\.?\s+Risk\s+Factors",
    "Item 7": r"Item\s+7\.?\s+Management[’']s\s+Discussion",
    "Item 7A": (
        r"Item\s+7A\.?\s+Quantitative\s+and\s+Qualitative\s+Disclosures"
        r"\s+About\s+Market\s+Risk"
    ),
}

def _get_sec(url: str) -> requests.Response:
    response = requests.get(url, headers=SEC_HEADERS, timeout=30)
    response.raise_for_status()
    return response


@lru_cache(maxsize=1)
def _cik_by_ticker() -> dict[str, int]:
    entries = _get_sec(SEC_TICKERS_URL).json()
    return {
        entry["ticker"].upper(): int(entry["cik_str"])
        for entry in entries.values()
    }


def fetch_filing_html(url: str) -> str:
    return _get_sec(url).text


def extract_sections(
    url: str, max_chars: int = 15_000, *, html: str | None = None
) -> dict[str, str]:
    """Extract configured Item sections from an HTML SEC filing.

    SEC filings commonly repeat Item headings in their table of contents. For
    each Item, this function collects every candidate and keeps the longest
    match, which should be the filing's body section rather than its ToC entry.
    """
    soup = BeautifulSoup(html if html is not None else fetch_filing_html(url), "html.parser")

    text = soup.get_text(separator="\n", strip=True)
    text_clean = text.replace("\xa0", " ")
    sections: dict[str, str] = {}

    for item, title_pattern in SECTION_PATTERNS.items():
        pattern = re.compile(
            rf"({title_pattern}[\s\S]+?)(?=\n\s*Item\s+\d{{1,2}}[A-Z]?\.?\b|\Z)",
            re.IGNORECASE,
        )
        matches = list(pattern.finditer(text_clean))

        if matches:
            longest_match = max(matches, key=lambda match: len(match.group(1)))
            sections[item] = longest_match.group(1).strip()[:max_chars]

    return sections


def get_latest_ten_k_url(ticker_symbol: str) -> str:
    """Return the newest Form 10-K primary document in SEC EDGAR."""
    ticker = ticker_symbol.strip().upper()
    cik = _cik_by_ticker().get(ticker)
    if cik is None:
        raise ValueError(f"No SEC CIK found for {ticker}.")

    recent = _get_sec(SEC_SUBMISSIONS_URL.format(cik=cik)).json()["filings"]["recent"]
    filings = zip(
        recent["form"],
        recent["filingDate"],
        recent["accessionNumber"],
        recent["primaryDocument"],
    )
    ten_ks = [filing for filing in filings if filing[0] == "10-K"]
    if not ten_ks:
        raise ValueError(f"No Form 10-K filing found for {ticker}.")

    _, _, accession, primary_document = max(ten_ks, key=lambda filing: filing[1])
    return (
        f"https://www.sec.gov/Archives/edgar/data/{cik}/"
        f"{accession.replace('-', '')}/{primary_document}"
    )

def url_to_pdf(url: str, output_path: str, *, html: str | None = None) -> None:
    """Print the SEC document with its HTML layout and images intact."""
    filing_html = html if html is not None else fetch_filing_html(url)
    base_url = url.rsplit("/", 1)[0] + "/"
    base_tag = f'<base href="{escape(base_url, quote=True)}">'
    head = re.search(r"<head(?:\s[^>]*)?>", filing_html, re.IGNORECASE)
    if not re.search(r"<base\b", filing_html, re.IGNORECASE):
        if head:
            filing_html = filing_html[:head.end()] + base_tag + filing_html[head.end():]
        else:
            filing_html = base_tag + filing_html

    missing_assets: list[str] = []

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(
            args=["--no-sandbox", "--no-zygote", "--disable-gpu"]
        )
        try:
            context = browser.new_context(java_script_enabled=False)
            page = context.new_page()

            def load_asset(route) -> None:
                asset_url = route.request.url
                if urlparse(asset_url).hostname != "www.sec.gov":
                    route.abort()
                    return
                try:
                    response = _get_sec(asset_url)
                    route.fulfill(
                        body=response.content,
                        content_type=response.headers.get("Content-Type", "application/octet-stream"),
                    )
                except requests.RequestException:
                    missing_assets.append(asset_url)
                    route.abort()

            page.route("**/*", load_asset)
            page.set_default_timeout(60_000)
            page.set_content(filing_html, wait_until="load", timeout=60_000)
            if missing_assets:
                raise RuntimeError(f"Could not load SEC filing assets: {missing_assets[:3]}")
            page.emulate_media(media="screen")
            page.pdf(
                path=output_path,
                format="Letter",
                print_background=True,
                prefer_css_page_size=True,
                margin={"top": "0", "bottom": "0", "left": "0", "right": "0"},
            )
        finally:
            browser.close()

if __name__ == "__main__":
    filing_url = get_latest_ten_k_url("MSFT")
    url_to_pdf(filing_url, "/tmp/MSFT_10K.pdf")
    print(extract_sections(filing_url))
