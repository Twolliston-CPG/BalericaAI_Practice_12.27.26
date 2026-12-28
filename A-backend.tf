terraform {
  backend "s3" {
    bucket = "terraformdatafilesdec01tw"
    key    = "master/BalericaAI_Practice_12.27.26/state"
    region = "us-east-1"
  }
}
