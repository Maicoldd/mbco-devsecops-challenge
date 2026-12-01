package pe.mibanco.reto;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class HelloController {

    static final String MESSAGE = "Hola Mibanco Challenge";

    @GetMapping("/")
    public String hello() {
        return MESSAGE;
    }
}
