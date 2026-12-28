# Example code: https://registry.terraform.io/providers/hashicorp/aws/3.76.1/docs/resources/key_pair
# The example is not OS-specific; the same resource is used for Linux servers.
resource "aws_key_pair" "my_linux_box" {
  key_name = "MyLinuxBox"
  # file() reads a file's contents as a string: https://developer.hashicorp.com/terraform/language/functions/file
  # path.module is the folder holding this file, so the key is found on any machine, including CI runners.
  public_key = file("${path.module}/keys/MyLinuxBox.pub")
}
