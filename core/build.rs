fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        println!("cargo:rerun-if-changed=src/storage_jni.c");
        cc::Build::new().file("src/storage_jni.c").compile("storage_jni");
    }
}
