//! Trust comes from the host token, independently of package identity and WebView2.
use windows::Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED};
use windows_sys::Win32::{
    Foundation::CloseHandle,
    Security::{GetTokenInformation, TokenIsAppContainer, TOKEN_QUERY},
    System::Threading::{GetCurrentProcess, OpenProcessToken},
};

pub(crate) fn isolated() -> Result<bool, &'static str> {
    const ERROR: &str = "WINDOWS_TOKEN: Windows could not verify the workspace permissions.";
    let mut token = std::ptr::null_mut();
    let (mut value, mut length) = (0u32, 0u32);
    // Open only the current process token. Both output buffers are DWORDs.
    unsafe {
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return Err(ERROR);
        }
        let ok = GetTokenInformation(
            token,
            TokenIsAppContainer,
            (&mut value as *mut u32).cast(),
            4,
            &mut length,
        );
        CloseHandle(token);
        if ok == 0 || length != 4 || value > 1 {
            return Err(ERROR);
        }
    }
    Ok(value == 1)
}

// An apartment is thread-affine. Keep it alive through the last release of the
// selected item, including errors and cancellation. Never send it to the STA.
pub(crate) struct Apartment(std::marker::PhantomData<*mut ()>);
impl Apartment {
    pub(crate) fn enter() -> windows::core::Result<Self> {
        unsafe { RoInitialize(RO_INIT_MULTITHREADED)? };
        Ok(Self(std::marker::PhantomData))
    }
}
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe { RoUninitialize() };
    }
}

pub(crate) fn worker<T>(
    run: impl FnOnce() -> windows::core::Result<T>,
) -> windows::core::Result<T> {
    let _apartment = Apartment::enter()?;
    run()
}
