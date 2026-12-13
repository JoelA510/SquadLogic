use super::{bytes, owned, LocalVault, Result};
use windows::{
    core::{Error, HRESULT},
    Data::Pdf::{PdfDocument, PdfPageRenderOptions},
    Graphics::Imaging::BitmapEncoder,
    Storage::Streams::{DataReader, DataWriter, InMemoryRandomAccessStream},
    Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
};
use zeroize::Zeroizing;

const E_INVALIDARG: HRESULT = HRESULT(0x8007_0057u32 as i32);
const MAX_SIDE: u32 = 1280;
const MAX_PNG: usize = 8 * 1024 * 1024;
const PDF_ERROR:&str="PERMIT_PDF: Windows could not display this PDF page. Check the page number or save the original attachment to open it in a PDF reader.";

/// The native window never navigates to the PDF. Only a single, bounded, rasterized page is
/// returned. The first four little-endian bytes carry the page count for keyboard navigation.
pub(crate) fn page(
    vault: &LocalVault,
    session: &str,
    league: &str,
    permit: &str,
    hash: &str,
    index: u32,
) -> Result<Vec<u8>> {
    let _claim = vault.claim_transfer()?;
    let input = vault.with_league(session, league, |db, actor| {
        owned(db, actor, league)?;
        let (file, data) = bytes(db, league, permit, Some(hash))?;
        if file.mime != "application/pdf" {
            return Err(PDF_ERROR.into());
        }
        Ok(Zeroizing::new(data))
    })?;
    let result = render(&input, index).map_err(|_| PDF_ERROR)?;
    vault.with_league(session, league, |conn, actor| {
        owned(conn, actor, league)?;
        let current = super::record(conn, league, permit)?.ok_or(super::SCOPE)?;
        if current["file"]["sha256"] != hash {
            return Err(super::STALE.into());
        }
        Ok(result)
    })
}
fn render(data: &[u8], index: u32) -> windows::core::Result<Vec<u8>> {
    #[cfg(test)]
    crate::isolation::initialize_test_host();
    // This worker is separate from the STA that owns the Tauri window and Win32 dialogs.
    unsafe {
        RoInitialize(RO_INIT_MULTITHREADED)?;
    }
    struct Apartment;
    impl Drop for Apartment {
        fn drop(&mut self) {
            unsafe { RoUninitialize() };
        }
    }
    let _apartment = Apartment;
    tauri::async_runtime::block_on(async {
        let input = InMemoryRandomAccessStream::new()?;
        let writer = DataWriter::CreateDataWriter(&input.GetOutputStreamAt(0)?)?;
        writer.WriteBytes(data)?;
        if writer.StoreAsync()?.await? as usize != data.len() {
            return Err(Error::from_hresult(E_INVALIDARG));
        }
        writer.DetachStream()?;
        input.Seek(0)?;
        let doc = PdfDocument::LoadFromStreamAsync(&input)?.await?;
        let count = doc.PageCount()?;
        if index >= count {
            return Err(Error::from_hresult(E_INVALIDARG));
        }
        let page = doc.GetPage(index)?;
        let size = page.Size()?;
        if !size.Width.is_finite()
            || !size.Height.is_finite()
            || size.Width <= 0.0
            || size.Height <= 0.0
        {
            return Err(Error::from_hresult(E_INVALIDARG));
        }
        let aspect = f64::from(size.Width) / f64::from(size.Height);
        let options = PdfPageRenderOptions::new()?;
        options.SetBitmapEncoderId(BitmapEncoder::PngEncoderId()?)?;
        let set_size = |side: u32| -> windows::core::Result<()> {
            let (w, h) = if aspect >= 1.0 {
                (side, ((side as f64 / aspect).round() as u32).max(1))
            } else {
                (((side as f64 * aspect).round() as u32).max(1), side)
            };
            options.SetDestinationWidth(w)?;
            options.SetDestinationHeight(h)
        };
        // Windows takes display-independent units here. Its output is physical pixels, including
        // the current device scale. Measure a small rendering before allocating the full page.
        set_size(128)?;
        let calibration = raster(&page, &options).await?;
        let (w, h) = dimensions(&calibration)?;
        let measured = w.max(h);
        let corrected =
            (128u64 * (MAX_SIDE - 4) as u64 / u64::from(measured)).clamp(1, MAX_SIDE as u64) as u32;
        set_size(corrected)?;
        let png = raster(&page, &options).await?;
        page.Close()?;
        let (w, h) = dimensions(&png)?;
        if w > MAX_SIDE || h > MAX_SIDE {
            return Err(Error::from_hresult(E_INVALIDARG));
        }
        let mut output = Vec::with_capacity(4 + png.len());
        output.extend_from_slice(&count.to_le_bytes());
        output.extend_from_slice(&png);
        Ok(output)
    })
}
fn dimensions(png: &[u8]) -> windows::core::Result<(u32, u32)> {
    if png.len() < 24 || !png.starts_with(b"\x89PNG\r\n\x1a\n") || &png[12..16] != b"IHDR" {
        return Err(Error::from_hresult(E_INVALIDARG));
    }
    let width = u32::from_be_bytes(png[16..20].try_into().unwrap());
    let height = u32::from_be_bytes(png[20..24].try_into().unwrap());
    if width == 0 || height == 0 {
        return Err(Error::from_hresult(E_INVALIDARG));
    }
    Ok((width, height))
}
async fn raster(
    page: &windows::Data::Pdf::PdfPage,
    options: &PdfPageRenderOptions,
) -> windows::core::Result<Vec<u8>> {
    let stream = InMemoryRandomAccessStream::new()?;
    page.RenderWithOptionsToStreamAsync(&stream, options)?
        .await?;
    let len = usize::try_from(stream.Size()?).map_err(|_| Error::from_hresult(E_INVALIDARG))?;
    if !(24..=MAX_PNG).contains(&len) {
        return Err(Error::from_hresult(E_INVALIDARG));
    }
    let reader = DataReader::CreateDataReader(&stream.GetInputStreamAt(0)?)?;
    if reader.LoadAsync(len as u32)?.await? as usize != len {
        return Err(Error::from_hresult(E_INVALIDARG));
    }
    let mut png = vec![0; len];
    reader.ReadBytes(&mut png)?;
    Ok(png)
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    fn two_page_pdf() -> Vec<u8> {
        let mut pdf = b"%PDF-1.4\n".to_vec();
        let mut offsets = vec![0];
        for (i, object) in [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 200] /Resources << >> >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 300] /Resources << >> >>",
        ]
        .iter()
        .enumerate()
        {
            offsets.push(pdf.len());
            writeln!(pdf, "{} 0 obj\n{}\nendobj", i + 1, object).unwrap();
        }
        let xref = pdf.len();
        writeln!(pdf, "xref\n0 5\n0000000000 65535 f ").unwrap();
        for offset in &offsets[1..] {
            writeln!(pdf, "{offset:010} 00000 n ").unwrap();
        }
        writeln!(
            pdf,
            "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF"
        )
        .unwrap();
        pdf
    }
    #[test]
    fn windows_renders_each_requested_page_at_bounded_dimensions() {
        let pdf = two_page_pdf();
        let first = render(&pdf, 0).unwrap();
        let second = render(&pdf, 1).unwrap();
        assert_eq!(first[..4], 2_u32.to_le_bytes());
        assert_eq!(second[..4], first[..4]);
        assert_ne!(first[4..], second[4..]);
        let (w1, h1) = dimensions(&first[4..]).unwrap();
        let (w2, h2) = dimensions(&second[4..]).unwrap();
        assert!(
            w1 > h1
                && h2 > w2
                && (1200..=MAX_SIDE).contains(&w1)
                && (1200..=MAX_SIDE).contains(&h2)
        );
        assert!(render(&pdf, 2).is_err());
        assert!(render(b"%PDF-unreadable", 0).is_err());
    }

    #[test]
    fn granted_reader_opens_named_pdf_pages_until_access_is_revoked() {
        use serde_json::{json, Value};
        use std::fs;
        use uuid::Uuid;

        struct Fixture(std::path::PathBuf);
        impl Drop for Fixture {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0); // Remove only this test's private temporary directory.
            }
        }
        let id = || Uuid::new_v4().to_string();
        let dir = Fixture(std::env::temp_dir().join(format!("sq-shared-pdf-{}", id())));
        let owner = LocalVault::new(dir.0.join("profiles"));
        let reader = LocalVault::new(dir.0.join("profiles"));
        let a = owner.create("Office".into(), None, None).unwrap();
        let b = reader.create("Assistant".into(), None, None).unwrap();
        let league=owner.league_action(&a.session,json!({"type":"createLeague","operationId":id(),"name":"Local league","seasonName":"Spring","seasonYear":2027})).unwrap();
        let l = league["id"].as_str().unwrap();
        let venue=owner.league_action(&a.session,json!({"type":"saveFacility","operationId":id(),"leagueId":l,"seasonId":league["seasonId"],"expectedRevision":0,"record":{"kind":"location","name":"Synthetic ground"}})).unwrap();
        let file = dir.0.join("Facility.pdf");
        fs::write(&file, two_page_pdf()).unwrap();
        let invoke = |action: Value| {
            super::super::run(
                &owner,
                &a.session,
                serde_json::from_value(action).unwrap(),
                |_| Ok(Some(file.clone().into())),
            )
            .unwrap()
        };
        let permit = invoke(
            json!({"type":"save","leagueId":l,"expectedRevision":1,"operationId":id(),"permit":{"issuer":"City","validFrom":"2027-01-01","validTo":"2027-06-30","locationIds":[venue["id"]],"fieldIds":[]}}),
        );
        let permit = permit["id"].as_str().unwrap();
        let preview = invoke(
            json!({"type":"chooseAttachment","leagueId":l,"permitId":permit,"expectedRevision":2}),
        );
        let saved = invoke(
            json!({"type":"confirmAttachment","leagueId":l,"permitId":permit,"expectedRevision":2,"operationId":id(),"previewId":preview["previewId"]}),
        );
        let hash = saved["file"]["sha256"].as_str().unwrap();
        let change = |change: &str, rev| {
            let mut r = json!({"type":"previewLocalAccess","expectedRevision":rev,"leagueId":l,"profileId":b.profile.id,"change":change});
            let preview = owner.league_action(&a.session, r.clone()).unwrap();
            r["type"] = json!("applyLocalAccess");
            r["operationId"] = json!(id());
            r["previewToken"] = preview["previewToken"].clone();
            owner.league_action(&a.session, r).unwrap();
        };
        change("grant", 3);
        let page_one = page(&reader, &b.session, l, permit, hash, 0).unwrap();
        let page_two = page(&reader, &b.session, l, permit, hash, 1).unwrap();
        assert_eq!(page_one[..4], 2_u32.to_le_bytes());
        assert_ne!(page_one[4..], page_two[4..]);
        assert_eq!(
            page_two,
            page(&owner, &a.session, l, permit, hash, 1).unwrap()
        );
        change("revoke", 4);
        assert!(page(&reader, &b.session, l, permit, hash, 1).is_err());
        assert!(super::super::preview_bytes(&reader, &b.session, l, permit, hash).is_err());
        assert_eq!(
            page_one,
            page(&owner, &a.session, l, permit, hash, 0).unwrap()
        );
    }
}
