{
  # target: x86, arm, etc.
  # platform: metal, cloud, etc.
  # mode: debug, release

  baseSpecs = {
    profile = "release";
    target = "x86_64-unknown-none";
    defaultFeatures = true;
    features = ["ipv6"];


    workspace = {
      overrides = {
        "supervisor"= {

        };
      };
    };
  };
}