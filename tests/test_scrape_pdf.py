"""Check the scraper with synthetic, in-memory responses."""

from importlib import import_module
from io import BytesIO
from pathlib import Path

import pytest
from pypdf import PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject
from requests import Response


@pytest.fixture
def scraper(monkeypatch):
    core = Path(__file__).resolve().parents[1] / "images" / "core" / "core_analysis"
    monkeypatch.syspath_prepend(str(core))
    return import_module("coyote.analysis.scrape_webpage")


def pdf_bytes(with_text):
    writer = PdfWriter()
    page = writer.add_blank_page(width=200, height=200)
    writer.add_metadata({"/Title": "Synthetic report"})
    if with_text:
        font = DictionaryObject({
            NameObject("/Type"): NameObject("/Font"),
            NameObject("/Subtype"): NameObject("/Type1"),
            NameObject("/BaseFont"): NameObject("/Helvetica"),
        })
        page[NameObject("/Resources")] = DictionaryObject({
            NameObject("/Font"): DictionaryObject({NameObject("/F1"): font}),
        })
        stream = DecodedStreamObject()
        stream.set_data(b"BT /F1 12 Tf 10 50 Td (A synthetic benchmark.) Tj ET")
        page[NameObject("/Contents")] = stream
    output = BytesIO()
    writer.write(output)
    return output.getvalue()


def stub_response(monkeypatch, scraper, content, content_type, **headers):
    response = Response()
    response.status_code = 200
    response._content = content
    response.headers.update({"Content-Type": content_type, **headers})
    monkeypatch.setattr(scraper.requests, "get", lambda *_args, **_kwargs: response)


def test_extensionless_pdf_uses_content_type(scraper, monkeypatch):
    stub_response(monkeypatch, scraper, pdf_bytes(True), "Application/PDF; charset=binary")
    assert scraper.scrape_webpage("https://example.org/download") == (
        "Synthetic report", "A synthetic benchmark.",
    )


def test_pdf_without_text_preserves_title_and_reports_the_empty_layer(scraper, monkeypatch, caplog):
    stub_response(monkeypatch, scraper, pdf_bytes(False), "application/pdf")
    with caplog.at_level("INFO"):
        assert scraper.scrape_webpage("https://example.org/download") == ("Synthetic report", "")
    assert "no extractable text" in caplog.text


def test_bad_pdf_keeps_the_empty_result_contract(scraper, monkeypatch, caplog):
    stub_response(monkeypatch, scraper, b"not a PDF document", "application/pdf")
    assert scraper.scrape_webpage("https://example.org/download") == ("", "")
    assert "Could not read PDF" in caplog.text


def test_html_with_pdf_suffix_still_uses_html_scraper(scraper, monkeypatch):
    html = b"<html><head><title>Ordinary page</title></head><body><p>A page.</p></body></html>"
    stub_response(monkeypatch, scraper, html, "text/html")
    monkeypatch.setattr(scraper.trafilatura, "extract", lambda *_args, **_kwargs: "A page.")
    assert scraper.scrape_webpage("https://example.org/fake.pdf") == ("Ordinary page", "A page.")
