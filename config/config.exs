import Config

if config_env() == :test do
  config :atomvm_ztl, nif_module: ZTL.NifStub
end
