//! Núcleo do Alfinete.
//!
//! Caminho até a simulação: 10.7.0.1 (devolvido ao próprio iPhone pelo túnel local)
//! -> Remote Pairing -> túnel TLS -> RSD -> DVT -> LocationSimulation.
//! O iOS mantém a posição só enquanto a conexão DVT está aberta, por isso a sessão
//! vive em uma thread própria que reenvia o ponto periodicamente.

use std::{
    ffi::{CStr, CString, c_char},
    net::{IpAddr, SocketAddr},
    os::fd::FromRawFd,
    path::Path,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use idevice::{
    IdeviceError, RsdService,
    cryptexd::{self, Cryptex1Assets},
    dvt::{location_simulation::LocationSimulationClient, remote_server::RemoteServerClient},
    lockdown::LockdownClient,
    mobile_image_mounter::ImageMounter,
    remote_pairing::{
        PairableHost, PairableHostInfo, RemotePairingClient, RpPairingFile, RpPairingSocket,
        connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use tokio::{
    net::TcpStream,
    runtime::Runtime,
    sync::{mpsc, oneshot},
    time::timeout,
};

const RESEND: Duration = Duration::from_secs(4);
const TCP_TIMEOUT: Duration = Duration::from_secs(5);
const STEP_TIMEOUT: Duration = Duration::from_secs(20);
const MOUNT_TIMEOUT: Duration = Duration::from_secs(120);

type Reply = oneshot::Sender<Result<(), String>>;

enum Command {
    Move(f64, f64, Reply),
    Stop(Reply),
}

struct Tunnel {
    adapter: AdapterHandle,
    handshake: RsdHandshake,
}

struct Session {
    commands: mpsc::Sender<Command>,
    alive: Arc<AtomicBool>,
}

static TUNNEL: Mutex<Option<Tunnel>> = Mutex::new(None);
static SESSION: Mutex<Option<Session>> = Mutex::new(None);

pub struct AlfHost {
    file: RpPairingFile,
    info: PairableHostInfo,
}

fn runtime() -> &'static Runtime {
    static RUNTIME: OnceLock<Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

fn fail(code: &str, detail: impl std::fmt::Display) -> String {
    format!("{code}|{detail}")
}

/// Aplica limite de tempo e converte o erro para "CODIGO|detalhe".
async fn step<T>(
    code: &str,
    limit: Duration,
    work: impl Future<Output = Result<T, IdeviceError>>,
) -> Result<T, String> {
    match timeout(limit, work).await {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(e)) => Err(fail(code, format!("{e:?}"))),
        Err(_) => Err(fail(code, "tempo esgotado")),
    }
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

fn answer(result: Result<(), String>) -> *mut c_char {
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(text) => CString::new(text.replace('\0', " "))
            .unwrap_or_default()
            .into_raw(),
    }
}

unsafe fn text(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err(fail("ARG", "texto ausente"));
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map(str::to_owned)
        .map_err(|e| fail("ARG", e))
}

unsafe fn give_data(data: Vec<u8>, out: *mut *mut u8, out_len: *mut usize) {
    let data = data.into_boxed_slice();
    unsafe {
        *out_len = data.len();
        *out = Box::into_raw(data) as *mut u8;
    }
}

// MARK: Conexão

async fn open_tunnel(pairing: &[u8], host: &str, target: SocketAddr) -> Result<Tunnel, String> {
    let mut file = RpPairingFile::from_bytes(pairing).map_err(|e| fail("PAIR", format!("{e:?}")))?;

    let stream = match timeout(TCP_TIMEOUT, TcpStream::connect(target)).await {
        Err(_) => return Err(fail("TUNNEL", "10.7.0.1 não respondeu")),
        Ok(Err(e)) if e.kind() == std::io::ErrorKind::ConnectionRefused => {
            return Err(fail("PORT", e));
        }
        Ok(Err(e)) if e.kind() == std::io::ErrorKind::PermissionDenied => {
            return Err(fail("LOCALNET", e));
        }
        Ok(Err(e)) => return Err(fail("TUNNEL", e)),
        Ok(Ok(stream)) => stream,
    };

    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), host);
    step(
        "PAIR",
        STEP_TIMEOUT,
        client.connect(&mut file, async || String::new()),
    )
    .await?;

    let port = step("CONNECT", STEP_TIMEOUT, client.create_tcp_listener()).await?;
    let stream = timeout(TCP_TIMEOUT, TcpStream::connect(SocketAddr::new(target.ip(), port)))
        .await
        .map_err(|_| fail("CONNECT", "túnel seguro sem resposta"))?
        .map_err(|e| fail("CONNECT", e))?;
    let tunnel = step(
        "CONNECT",
        STEP_TIMEOUT,
        connect_tls_psk_tunnel_native(stream, client.encryption_key()),
    )
    .await?;

    let parse = |ip: &str| ip.parse::<IpAddr>().map_err(|e| fail("CONNECT", e));
    let local = parse(&tunnel.info.client_address)?;
    let remote = parse(&tunnel.info.server_address)?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;

    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), local, remote);
    adapter.set_mss(mtu.clamp(1280, 8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let rsd = timeout(STEP_TIMEOUT, adapter.connect(rsd_port))
        .await
        .map_err(|_| fail("CONNECT", "RSD sem resposta"))?
        .map_err(|e| fail("CONNECT", format!("{e:?}")))?;
    let handshake = step("CONNECT", STEP_TIMEOUT, RsdHandshake::new(rsd)).await?;
    Ok(Tunnel { adapter, handshake })
}

async fn image_ready(tunnel: &mut Tunnel, cryptex: bool) -> Result<bool, String> {
    if cryptex {
        let installed = step(
            "IMAGE",
            STEP_TIMEOUT,
            cryptexd::installed_ddi(&mut tunnel.adapter, &mut tunnel.handshake),
        )
        .await;
        if matches!(installed, Ok(Some(_))) {
            return Ok(true);
        }
    }
    // A imagem também pode ter sido montada pelo caminho clássico (Xcode, por exemplo).
    let mut mounter = step(
        "IMAGE",
        STEP_TIMEOUT,
        ImageMounter::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake),
    )
    .await?;
    let found = timeout(STEP_TIMEOUT, mounter.lookup_image("Personalized")).await;
    Ok(matches!(found, Ok(Ok(signature)) if !signature.is_empty()))
}

async fn image_mount(tunnel: &mut Tunnel, cryptex: bool, dir: &Path) -> Result<(), String> {
    if let Ok(mut mounter) = step(
        "IMAGE",
        STEP_TIMEOUT,
        ImageMounter::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake),
    )
    .await
        && let Ok(Ok(false)) = timeout(STEP_TIMEOUT, mounter.query_developer_mode_status()).await
    {
        return Err(fail("DEVMODE", "desativado"));
    }

    if cryptex {
        let assets = Cryptex1Assets::load(dir)
            .await
            .map_err(|e| fail("FILES", format!("{e:?}")))?;
        return step(
            "IMAGE",
            MOUNT_TIMEOUT,
            cryptexd::install_ddi(&mut tunnel.adapter, &mut tunnel.handshake, &assets),
        )
        .await
        .map(|_| ());
    }

    let read = |name: &str| std::fs::read(dir.join(name)).map_err(|e| fail("FILES", e));
    let image = read("Image.dmg")?;
    let trust = read("Image.dmg.trustcache")?;
    let manifest = read("BuildManifest.plist")?;

    let mut lockdown = step(
        "IMAGE",
        STEP_TIMEOUT,
        LockdownClient::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake),
    )
    .await?;
    let chip = step(
        "IMAGE",
        STEP_TIMEOUT,
        lockdown.get_value(Some("UniqueChipID"), None),
    )
    .await?
    .as_unsigned_integer()
    .ok_or_else(|| fail("IMAGE", "UniqueChipID ausente"))?;

    let mut mounter = step(
        "IMAGE",
        STEP_TIMEOUT,
        ImageMounter::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake),
    )
    .await?;
    step(
        "IMAGE",
        MOUNT_TIMEOUT,
        mounter.mount_personalized_rsd(
            &mut tunnel.adapter,
            &mut tunnel.handshake,
            image,
            trust,
            &manifest,
            None,
            chip,
        ),
    )
    .await
}

async fn run_session(
    mut tunnel: Tunnel,
    mut point: (f64, f64),
    mut commands: mpsc::Receiver<Command>,
    ready: Reply,
) {
    // `tunnel` precisa viver até o fim: fechar o adaptador derruba a simulação.
    let mut server: RemoteServerClient<Box<dyn idevice::ReadWrite>> = match step(
        "SERVICE",
        STEP_TIMEOUT,
        RemoteServerClient::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake),
    )
    .await
    {
        Ok(server) => server,
        Err(e) => {
            let _ = ready.send(Err(e));
            return;
        }
    };
    let mut simulation = match step(
        "SERVICE",
        STEP_TIMEOUT,
        LocationSimulationClient::new(&mut server),
    )
    .await
    {
        Ok(simulation) => simulation,
        Err(e) => {
            let _ = ready.send(Err(e));
            return;
        }
    };
    let first = step("SERVICE", STEP_TIMEOUT, simulation.set(point.0, point.1)).await;
    let failed = first.is_err();
    let _ = ready.send(first);
    if failed {
        return;
    }

    loop {
        match timeout(RESEND, commands.recv()).await {
            Err(_) => {
                if step("SERVICE", STEP_TIMEOUT, simulation.set(point.0, point.1))
                    .await
                    .is_err()
                {
                    return;
                }
            }
            Ok(Some(Command::Move(lat, lon, reply))) => {
                point = (lat, lon);
                let result = step("SERVICE", STEP_TIMEOUT, simulation.set(lat, lon)).await;
                let failed = result.is_err();
                let _ = reply.send(result);
                if failed {
                    return;
                }
            }
            Ok(Some(Command::Stop(reply))) => {
                let _ = reply.send(step("SERVICE", TCP_TIMEOUT, simulation.clear()).await);
                return;
            }
            Ok(None) => return,
        }
    }
}

fn send(make: impl FnOnce(Reply) -> Command) -> Result<(), String> {
    let commands = lock(&SESSION)
        .as_ref()
        .filter(|s| s.alive.load(Ordering::SeqCst))
        .map(|s| s.commands.clone())
        .ok_or_else(|| fail("LOST", "sessão encerrada"))?;
    runtime().block_on(async move {
        let (reply, result) = oneshot::channel();
        commands
            .send(make(reply))
            .await
            .map_err(|_| fail("LOST", "sessão encerrada"))?;
        result.await.map_err(|_| fail("LOST", "sessão encerrada"))?
    })
}

// MARK: API em C

/// # Safety
/// `text` deve ter vindo desta biblioteca, ou ser NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_string_free(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) });
    }
}

/// # Safety
/// `data`/`len` devem ter vindo desta biblioteca, ou `data` ser NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_data_free(data: *mut u8, len: usize) {
    if !data.is_null() {
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(data, len)) });
    }
}

/// # Safety
/// Ponteiros válidos e não nulos.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_pair_prepare(
    name: *const c_char,
    out_service_id: *mut *mut c_char,
    out_txt: *mut *mut u8,
    out_txt_len: *mut usize,
) -> *mut AlfHost {
    let Ok(name) = (unsafe { text(name) }) else {
        return std::ptr::null_mut();
    };
    let file = RpPairingFile::generate(&name);
    let mut info = PairableHostInfo::generate(&name, "Mac17,7");
    info.allows_pinless_pairing = true;

    let mut records = plist::Dictionary::new();
    for (key, value) in info.mdns_txt_records(&file.identifier) {
        records.insert(key, plist::Value::String(value));
    }
    let mut txt = Vec::new();
    let encoded = plist::to_writer_xml(&mut txt, &plist::Value::Dictionary(records));
    let (Ok(()), Ok(id)) = (encoded, CString::new(file.identifier.clone())) else {
        return std::ptr::null_mut();
    };
    unsafe {
        *out_service_id = id.into_raw();
        give_data(txt, out_txt, out_txt_len);
    }
    Box::into_raw(Box::new(AlfHost { file, info }))
}

/// O descritor é duplicado: quem chamou continua dono do original.
///
/// # Safety
/// `host` válido, `fd` um socket TCP conectado, saídas não nulas.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_pair_accept(
    host: *const AlfHost,
    fd: i32,
    out_pairing: *mut *mut u8,
    out_len: *mut usize,
) -> *mut c_char {
    let host = unsafe { &*host };
    let mut file = host.file.clone();
    let info = host.info.clone();
    let result = runtime().block_on(async {
        let copy = unsafe { libc::dup(fd) };
        if copy < 0 {
            return Err(fail("PAIR", std::io::Error::last_os_error()));
        }
        let stream = unsafe { std::net::TcpStream::from_raw_fd(copy) };
        stream.set_nonblocking(true).map_err(|e| fail("PAIR", e))?;
        let stream = TcpStream::from_std(stream).map_err(|e| fail("PAIR", e))?;
        let mut responder = PairableHost::new(RpPairingSocket::new_device(stream), info);
        step(
            "PAIR",
            MOUNT_TIMEOUT,
            responder.accept(&mut file, |_pin| async {}),
        )
        .await?;
        Ok(file.to_bytes())
    });
    answer(result.map(|bytes| unsafe { give_data(bytes, out_pairing, out_len) }))
}

/// # Safety
/// `host` deve ter vindo de `alf_pair_prepare`, ou ser NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_pair_free(host: *mut AlfHost) {
    if !host.is_null() {
        drop(unsafe { Box::from_raw(host) });
    }
}

/// # Safety
/// Ponteiros válidos.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_open(
    pairing: *const u8,
    len: usize,
    host_name: *const c_char,
    ip: *const c_char,
    port: u16,
) -> *mut c_char {
    answer((|| {
        if pairing.is_null() {
            return Err(fail("ARG", "pareamento ausente"));
        }
        let pairing = unsafe { std::slice::from_raw_parts(pairing, len) };
        let host = unsafe { text(host_name) }?;
        let ip: IpAddr = unsafe { text(ip) }?.parse().map_err(|e| fail("ARG", e))?;
        *lock(&SESSION) = None;
        let mut slot = lock(&TUNNEL);
        *slot = None;
        *slot = Some(runtime().block_on(open_tunnel(pairing, &host, SocketAddr::new(ip, port)))?);
        Ok(())
    })())
}

/// # Safety
/// `out_ready` válido.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_image_ready(cryptex: bool, out_ready: *mut bool) -> *mut c_char {
    let mut slot = lock(&TUNNEL);
    answer(
        slot.as_mut()
            .ok_or_else(|| fail("LOST", "túnel fechado"))
            .and_then(|t| runtime().block_on(image_ready(t, cryptex)))
            .map(|ready| unsafe { *out_ready = ready }),
    )
}

/// # Safety
/// `directory` válido.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alf_image_mount(cryptex: bool, directory: *const c_char) -> *mut c_char {
    let mut slot = lock(&TUNNEL);
    answer(unsafe { text(directory) }.and_then(|dir| {
        let tunnel = slot
            .as_mut()
            .ok_or_else(|| fail("LOST", "túnel fechado"))?;
        runtime().block_on(image_mount(tunnel, cryptex, Path::new(&dir)))
    }))
}

#[unsafe(no_mangle)]
pub extern "C" fn alf_start(latitude: f64, longitude: f64) -> *mut c_char {
    answer((|| {
        let tunnel = lock(&TUNNEL)
            .take()
            .ok_or_else(|| fail("LOST", "túnel fechado"))?;
        let (commands, receiver) = mpsc::channel(8);
        let (ready, result) = oneshot::channel();
        let alive = Arc::new(AtomicBool::new(true));
        let flag = alive.clone();
        std::thread::Builder::new()
            .name("alfinete-sessao".into())
            .spawn(move || {
                runtime().block_on(run_session(tunnel, (latitude, longitude), receiver, ready));
                flag.store(false, Ordering::SeqCst);
            })
            .map_err(|e| fail("SERVICE", e))?;
        runtime()
            .block_on(result)
            .map_err(|_| fail("SERVICE", "sessão encerrada"))??;
        *lock(&SESSION) = Some(Session { commands, alive });
        Ok(())
    })())
}

#[unsafe(no_mangle)]
pub extern "C" fn alf_move(latitude: f64, longitude: f64) -> *mut c_char {
    answer(send(|reply| Command::Move(latitude, longitude, reply)))
}

#[unsafe(no_mangle)]
pub extern "C" fn alf_is_alive() -> bool {
    lock(&SESSION)
        .as_ref()
        .is_some_and(|s| s.alive.load(Ordering::SeqCst))
}

#[unsafe(no_mangle)]
pub extern "C" fn alf_stop() -> *mut c_char {
    let result = send(Command::Stop);
    *lock(&SESSION) = None;
    *lock(&TUNNEL) = None;
    // Sem sessão o iOS já voltou sozinho para o GPS real.
    answer(match result {
        Err(e) if e.starts_with("LOST") => Ok(()),
        other => other,
    })
}
